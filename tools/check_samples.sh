#!/usr/bin/env bash
# tools/check_samples.sh - compute the facts about the 4 manual samples
# (exercise 3, question 9(b)) directly from the files in raw/.
# Run from the project root, no arguments. Every number in SOURCE.md and in
# our notes about these samples comes from this script, not from typing.
#
# The manual samples (15-19 Nov 2026) are four files per sample:
#   raw/DAY/HHMM_or.json        OpenRouter model catalog (/api/v1/models)
#   raw/DAY/HHMM_hf.json        Hugging Face trending models (/api/models)
#   raw/DAY/HHMM_modelsdev.json models.dev (each provider's own list price)
#   raw/DAY/HHMM_gpu.json       InferCPI latest values
# Their HHMM is Israel time (UTC+2), not UTC - see README, "What broke".

set -u
MODEL_OR="openai/gpt-oss-120b"

SAMPLES=$(ls raw/*/*_or.json 2>/dev/null | sed 's/_or\.json$//' | sort)
[ -z "$SAMPLES" ] && { echo "no manual samples found in raw/"; exit 1; }

echo "== 1. Size of one sample (all four files)"
for s in $SAMPLES; do
    bytes=$(cat "$s"_*.json | wc -c)
    gz=$(cat "$s"_*.json | gzip -9 | wc -c)
    md=$(wc -c < "$s"_modelsdev.json)
    echo "$s  total=${bytes} B  gzip=${gz} B  (models.dev alone: ${md} B)"
done

echo
echo "== 2. OpenRouter catalog: number of models, new models, price changes"
prev=""
for s in $SAMPLES; do
    n=$(jq '.data | length' "$s"_or.json)
    line="$s  models=$n"
    if [ -n "$prev" ]; then
        new=$(jq -n --slurpfile a "$prev"_or.json --slurpfile b "$s"_or.json \
            '($a[0].data | map(.id)) as $old | [$b[0].data[].id | select(. as $x | $old | index($x) | not)] | length')
        gone=$(jq -n --slurpfile a "$prev"_or.json --slurpfile b "$s"_or.json \
            '($b[0].data | map(.id)) as $now | [$a[0].data[].id | select(. as $x | $now | index($x) | not)] | length')
        changed=$(jq -n --slurpfile a "$prev"_or.json --slurpfile b "$s"_or.json \
            '($a[0].data | map({key: .id, value: .pricing}) | from_entries) as $p
             | [$b[0].data[] | select($p[.id] != null and $p[.id] != .pricing)] | length')
        line="$line  new=$new  removed=$gone  price_changed=$changed"
    fi
    echo "$line"
    prev=$s
done
echo "New model ids, first to last sample:"
first=$(echo "$SAMPLES" | head -1); last=$(echo "$SAMPLES" | tail -1)
jq -n -r --slurpfile a "$first"_or.json --slurpfile b "$last"_or.json \
    '($a[0].data | map(.id)) as $old | $b[0].data[].id | select(. as $x | $old | index($x) | not)' | sed 's/^/  /'

echo
echo "== 3. $MODEL_OR: catalog price on OpenRouter (USD per 1M tokens)"
for s in $SAMPLES; do
    jq -r --arg m "$MODEL_OR" --arg s "$s" '.data[] | select(.id == $m) | .pricing
        | "\($s)  input=\((.prompt|tonumber)*1e6)  output=\((.completion|tonumber)*1e6)  cache_read=\(((.input_cache_read // "0")|tonumber)*1e6)"' "$s"_or.json
done

echo
echo "== 4. models.dev: entries for gpt-oss-120b, and a few list prices (USD per 1M)"
# An "entry" is one provider's listing of the model, matched by canonical_model_id.
# One provider can list the same model more than once (e.g. two plans).
for s in $SAMPLES; do
    jq -r --arg s "$s" --arg m "$MODEL_OR" '
        [to_entries[] | select(.value | type == "object")] as $p
        | [$p[] | .key as $prov | (.value.models // {}) | to_entries[]
           | select((.value.canonical_model_id // "") == $m) | {prov: $prov, cost: .value.cost}] as $e
        | def price($id): ([$e[] | select(.prov == $id) | .cost.input][0]);
          "\($s)  providers_in_file=\($p | length)  entries=\($e | length)  distinct_providers=\($e | map(.prov) | unique | length)  groq=\(price("groq"))  deepinfra=\(price("deepinfra"))  llmgateway=\(price("llmgateway"))"' "$s"_modelsdev.json
done

echo
echo "== 5. Hugging Face trending list: gpt-oss-120b popularity"
for s in $SAMPLES; do
    jq -r --arg s "$s" '.[] | select(.id == "openai/gpt-oss-120b")
        | "\($s)  likes=\(.likes)  trendingScore=\(.trendingScore)  downloads_30d=\(.downloads)"' "$s"_hf.json
done

echo
echo "== 6. InferCPI: H100 SXM rental price on the spot market (USD per GPU-hour)"
for s in $SAMPLES; do
    jq -r --arg s "$s" '.latest as $l
        | "\($s)  median=\($l["gpu_spot/h100_sxm_median_usd_hr"].value)  p10=\($l["gpu_spot/h100_sxm_p10_usd_hr"].value)  value_date=\($l["gpu_spot/h100_sxm_median_usd_hr"].date)"' "$s"_gpu.json
done
exit 0
