#!/usr/bin/env bash
# bin/analyse.sh - answer the project's questions from data/dataset.csv.
# Run from the project root, no arguments. Writes data/findings.json.
# The same dataset.csv always gives the same findings.json.
#
#   price_vs_reliability  is the cheapest provider also the least reliable?
#   tier_reliability      are a provider's budget offers less reliable than its standard ones?
#   price_gaps            same provider and model: OpenRouter vs Hugging Face vs its own list price
#   availability_by_hour  at which hours (UTC) does availability drop?
#
# How we compare:
# * Providers sell the same model in service tiers (budget: flex, spot; premium: fast, ...).
#   A provider's price is its cheapest STANDARD offer, so tiers are not mixed.
# * Prices are compared only inside the same round (list prices: the same UTC day), so a
#   period in which one source is missing does not look like a price difference.
# * A provider, or a pair of prices, seen in fewer than MIN_ROUNDS rounds is left out.
# Prices are output prices, USD per million tokens. Missing values are never estimated.
set -euo pipefail
export LC_ALL=C

IN_FILE="data/dataset.csv"
OUT_FILE="data/findings.json"
MIN_ROUNDS=24     # one day of hourly rounds
SAME_PCT=1        # prices less than 1% apart count as equal

if [ ! -s "$IN_FILE" ]; then
  echo "ERROR: $IN_FILE is missing or empty; run bin/normalise.sh first" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

# One pass, one round at a time (the rows are sorted by time). No text field contains a
# comma, so the quotes can be dropped and the line split on commas.
awk -F, -v OFS='\t' -v min_rounds="$MIN_ROUNDS" '
  # Service tier from the last parts of the offer name, e.g. fireworks/us/spot -> budget
  function tier(tag,   n, a, i) {
    n = split(tag, a, "/")
    for (i = 2; i <= n; i++) {
      if (a[i] ~ /^(flex|spot|contributor)$/) return "budget"
      if (a[i] ~ /^(fast|ultrafast|highspeed|turbo|priority|prime)$/) return "premium"
    }
    return "standard"
  }
  # models.dev entries that are not the standard paid offer
  function special(id) { return tolower(id) ~ /[-:\/](free|fast|ultrafast|flex|spot|latest)(-api)?$/ }
  # End of a round: turn what we collected for it into sums and price pairs.
  function flush(   k, p, m) {
    for (k in or_min) {
      rounds[k]++; price_sum[k] += or_min[k]
      if (up_n[k]) { rel_sum[k] += up_sum[k] / up_n[k]; rel_n[k]++ }
      if (k in hf_min) print "PAIR", "openrouter_vs_huggingface", k, or_min[k], hf_min[k]
      if (list_day[k] == day) print "PAIR", "openrouter_vs_list", k, or_min[k], list[k]
    }
    for (k in hf_min)
      if (list_day[k] == day) print "PAIR", "huggingface_vs_list", k, hf_min[k], list[k]
    # Budget offers against the standard offers of the same provider and model
    for (k in tier_n) {
      split(k, p, SUBSEP)
      if (p[1] == "standard") continue
      m = "standard" SUBSEP p[2]
      if (m in tier_n) {
        cmp_n[p[1]]++
        cmp_t[p[1]] += tier_sum[k] / tier_n[k]; cmp_s[p[1]] += tier_sum[m] / tier_n[m]
      }
    }
    m = 0; for (k in models) m++
    if (m > max_models) max_models = m
    if (hour_n) { r++; r_models[r] = m; r_line[r] = "HOUR" OFS substr(now, 12, 2) OFS hour_sum / hour_n OFS 100 * hour_low / hour_n }
    split("", or_min); split("", hf_min); split("", up_n); split("", up_sum)
    split("", tier_n); split("", tier_sum); split("", models)
    hour_n = hour_sum = hour_low = 0
  }
  NR == 1 { next }
  {
    gsub(/"/, "")
    if ($1 != now) { if (now != "") flush(); now = $1; day = substr($1, 1, 10); if (first == "") first = $1 }
    rows++; k = $3 OFS $4; price = $8 + 0
    if ($2 == "openrouter") {
      models[$3] = 1
      if ($12 != "") { hour_n++; hour_sum += $12; if ($12 + 0 < 95) hour_low++ }
      t = tier($5)
      if ($13 != "") { tier_n[t, k]++; tier_sum[t, k] += $13 }
      if (t != "standard" || $8 == "" || price <= 0) next
      if (!(k in or_min) || price < or_min[k]) { or_min[k] = price; up_n[k] = up_sum[k] = 0 }
      if (price == or_min[k] && $13 != "") { up_n[k]++; up_sum[k] += $13 }
    } else if ($8 != "" && price > 0) {
      if ($2 == "huggingface") {
        if (!(k in hf_min) || price < hf_min[k]) hf_min[k] = price
      } else if ($2 == "modelsdev" && !special($5)) {
        if (list_day[k] != day || price < list[k]) list[k] = price
        list_day[k] = day
      }
    }
  }
  END {
    flush()
    print "META", rows, first, now
    for (k in rounds) if (rounds[k] >= min_rounds && rel_n[k])
      print "PROV", k, rounds[k], price_sum[k] / rounds[k], rel_sum[k] / rel_n[k]
    for (k in cmp_n) print "TIER", k, cmp_n[k], cmp_t[k] / cmp_n[k], cmp_s[k] / cmp_n[k]
    # A round with a failed OpenRouter request misses some models: not comparable, left out.
    for (i = 1; i <= r; i++) if (r_models[i] == max_models) print r_line[i]
  }' "$IN_FILE" > "${TMP_DIR}/lines.tsv"

# Price pairs -> per provider and model: rounds, mean prices, median gap in %, share of equal rounds.
awk -F'\t' -v OFS='\t' '$1 == "PAIR" { printf "%s\t%s\t%s\t%s\t%s\t%.6f\n", $2, $3, $4, $5, $6, ($5 / $6 - 1) * 100 }' \
    "${TMP_DIR}/lines.tsv" | sort -t"$(printf '\t')" -k1,1 -k2,2 -k3,3 -k6,6g \
  | awk -F'\t' -v OFS='\t' -v min_rounds="$MIN_ROUNDS" -v same="$SAME_PCT" '
      function out() {
        if (n >= min_rounds)
          print "GAP", key, n, a / n, b / n, (n % 2 ? g[(n + 1) / 2] : (g[n / 2] + g[n / 2 + 1]) / 2), 100 * eq / n
      }
      { k = $1 OFS $2 OFS $3
        if (k != key) { out(); key = k; n = a = b = eq = 0 }
        n++; a += $4; b += $5; g[n] = $6; if ($6 > -same && $6 < same) eq++ }
      END { out() }' > "${TMP_DIR}/gaps.tsv"

grep -v '^PAIR' "${TMP_DIR}/lines.tsv" | cat - "${TMP_DIR}/gaps.tsv" | sort \
  | jq -R -s --argjson min_rounds "$MIN_ROUNDS" --argjson same "$SAME_PCT" '
  def rnd($d): pow(10; $d) as $p | (. * $p | round) / $p;
  def mean: add / length;
  def median: sort | if length % 2 == 1 then .[(length - 1) / 2] else (.[length / 2 - 1] + .[length / 2]) / 2 end;
  # ranks, ties get their average rank
  def ranks: . as $v | map(. as $x | ([$v[] | select(. < $x)] | length) + (([$v[] | select(. == $x)] | length) + 1) / 2);
  def pearson($x; $y): ($x | mean) as $mx | ($y | mean) as $my
    | ([range($x | length) | ($x[.] - $mx) * ($y[.] - $my)] | add) as $c
    | ([$x[] | . - $mx | . * .] | add) as $vx | ([$y[] | . - $my | . * .] | add) as $vy
    | if $vx == 0 or $vy == 0 then null else $c / (($vx * $vy) | sqrt) end;
  def gap_summary: {pairs: length,
      same_price: (map(select(.median_gap_pct | fabs < $same)) | length),
      first_is_dearer: (map(select(.median_gap_pct >= $same)) | length),
      first_is_cheaper: (map(select(.median_gap_pct <= -$same)) | length)};

  [split("\n")[] | select(length > 0) | split("\t")] as $l
  | ($l | map(select(.[0] == "META"))[0]) as $meta
  | ([$l[] | select(.[0] == "PROV") | {model: .[1], provider: .[2], rounds: (.[3] | tonumber),
        price: (.[4] | tonumber), uptime: (.[5] | tonumber)}]
     | group_by(.model) | map(select(length >= 3) | sort_by(.price, .provider)
        | (length / 3 | floor) as $third | . as $p
        | {model: .[0].model, providers: length,
           cheapest_provider: .[0].provider, cheapest_price: (.[0].price | rnd(4)), cheapest_uptime_pct: (.[0].uptime | rnd(2)),
           least_reliable_provider: (min_by(.uptime).provider), least_reliable_price: (min_by(.uptime).price | rnd(4)),
           least_reliable_uptime_pct: (min_by(.uptime).uptime | rnd(2)),
           cheapest_is_least_reliable: (.[0].provider == min_by(.uptime).provider),
           cheapest_reliability_rank: ([.[] | select(.uptime > $p[0].uptime)] | length + 1),
           median_uptime_pct: (map(.uptime) | median | rnd(2)),
           cheapest_third_uptime_pct: (.[:$third] | map(.uptime) | mean | rnd(2)),
           dearest_third_uptime_pct: (.[-$third:] | map(.uptime) | mean | rnd(2)),
           price_uptime_rank_correlation: (pearson(map(.price) | ranks; map(.uptime) | ranks) | if . == null then null else rnd(2) end),
           offers: map({provider, rounds, price: (.price | rnd(4)), uptime_pct: (.uptime | rnd(2))})})) as $rel
  | [$l[] | select(.[0] == "TIER") | {tier: .[1], comparisons: (.[2] | tonumber),
        tier_uptime_pct: (.[3] | tonumber | rnd(2)), standard_uptime_pct: (.[4] | tonumber | rnd(2))}] as $tiers
  | [$l[] | select(.[0] == "GAP") | {comparison: .[1], model: .[2], provider: .[3], rounds: (.[4] | tonumber),
        first_price: (.[5] | tonumber | rnd(4)), second_price: (.[6] | tonumber | rnd(4)),
        median_gap_pct: (.[7] | tonumber | rnd(1)), rounds_same_price_pct: (.[8] | tonumber | rnd(1))}] as $gaps
  | ([$l[] | select(.[0] == "HOUR") | {h: (.[1] | tonumber), up: (.[2] | tonumber), low: (.[3] | tonumber)}]
     | group_by(.h) | map((map(.up) | mean) as $m
        | {hour_utc: .[0].h, rounds: length, mean_uptime_pct: ($m | rnd(3)), median_uptime_pct: (map(.up) | median | rnd(3)),
           standard_error: (if length > 1 then ((map(.up - $m | . * .) | add) / (length - 1) / length | sqrt | rnd(3)) else null end),
           offers_below_95_pct: (map(.low) | mean | rnd(2))})) as $hours
  | {period: {first_sample_utc: $meta[2], last_sample_utc: $meta[3], rows: ($meta[1] | tonumber)},
     method: {price: "cheapest standard-tier output price, USD per million tokens",
              reliability: "mean uptime over the last day (OpenRouter)",
              min_rounds: $min_rounds, same_price_within_pct: $same},
     summary: {
       models: ($rel | length),
       models_where_cheapest_is_least_reliable: ($rel | map(select(.cheapest_is_least_reliable)) | length),
       models_where_cheapest_is_at_or_above_median_uptime: ($rel | map(select(.cheapest_uptime_pct >= .median_uptime_pct)) | length),
       models_where_cheapest_third_is_less_reliable_than_dearest_third: ($rel | map(select(.cheapest_third_uptime_pct < .dearest_third_uptime_pct)) | length),
       median_price_uptime_rank_correlation: ($rel | map(.price_uptime_rank_correlation | values) | if length > 0 then (median | rnd(2)) else null end),
       price_gaps: ($gaps | group_by(.comparison) | map({key: .[0].comparison, value: gap_summary}) | from_entries),
       worst_hour_utc: (if ($hours | length) > 0 then ($hours | min_by(.mean_uptime_pct).hour_utc) else null end),
       best_hour_utc: (if ($hours | length) > 0 then ($hours | max_by(.mean_uptime_pct).hour_utc) else null end),
       hour_range_pct_points: (if ($hours | length) > 0 then (($hours | map(.mean_uptime_pct) | max - min) | rnd(3)) else null end)},
     price_vs_reliability: $rel, tier_reliability: $tiers, price_gaps: $gaps, availability_by_hour: $hours}
  ' > "${TMP_DIR}/findings.json"

mv "${TMP_DIR}/findings.json" "$OUT_FILE"
echo "wrote ${OUT_FILE}" >&2
