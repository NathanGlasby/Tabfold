# Testing how well Tabfold groups tabs

The 157 sidebars in [Cases](Sources/GroupingBenchmark/Cases) use invented titles and sites. The benchmark never opens a browser or moves tabs. Run these commands from the project root.

## Check the examples offline

```sh
swift test --package-path Benchmarks/Grouping
python3 -B Benchmarks/Grouping/test_compare.py
swift run --package-path Benchmarks/Grouping GroupingBenchmark --set all
```

The 22 `legacy` examples recover the original Tabfold comparison. The other sets cover 24 development examples, 18 holdout examples and 8 harder cases. They include ambiguous words, repeated sites, missing titles, instructions inside page titles, existing groups, several languages and automatic checks with only a few new tabs.

Use the development set for tuning. Choose a candidate before checking the holdout set and report failures as well as scores. The separate `validation` set adds 24 independently written sidebars, including five where every tab should stay put. The 30 `probes` cases give us a fresh check after changes prompted by the validation results. Once you've tuned against a set, use fresh examples to check whether the improvement holds up.

Use `--set standard` for those 126 examples. The 12 additional `wide` examples have 19 to 64 loose tabs and up to 40 existing groups. They test long titles, ambiguous subjects, hidden titles and new arrivals in a busy window. The score covers the whole sidebar after one request. When a model can only read part of it, expected connections outside that part still count as missed. Report these results separately so a few large groups don't dominate the comparison.

Use `--set large` for all 31 busy windows. Alongside `wide`, this includes ten independently written windows in `busy` and nine more in `arrivals`. Seven of those last nine simulate automatic checks. A group of older tabs without a new arrival should stay put, even when all its pages go together.

## Compare live models

A live Apple Intelligence run stays on the Mac. A live Codex run sends the synthetic examples through the signed-in ChatGPT account and uses its allowance. Each example is a separate request. Substitute an available model ID for `gpt-6-luna`.

```sh
mkdir -p .build/grouping-results
swift run --package-path Benchmarks/Grouping GroupingBenchmark --apple \
    --set development --label baseline --output .build/grouping-results/apple.jsonl
swift run --package-path Benchmarks/Grouping GroupingBenchmark --codex gpt-6-luna \
    --set development --label baseline --output .build/grouping-results/luna.jsonl
python3 Benchmarks/Grouping/compare.py .build/grouping-results/{apple,luna}.jsonl
```

Use `--cases shared-host,existing-trap` to pick specific IDs within the selected set. Rerunning a command skips completed cases, including failures. Choose a new file for a retry or a different build. Each journal records the model, input digest, time limit, elapsed seconds, answer, accepted moves and scores. It rejects conflicting inputs and incomplete final lines. Keep the original journals.

The default timeout is 90 seconds. Use `--timeout 45` to model a shorter attempt or `--timeout 600` to measure slow answers. A timeout puts a lower bound on the wait. It doesn't tell us when that call would have answered. A retry is a new measurement.

The journal records both elapsed seconds and the time your Mac spent awake during each request. A gap of half a second or more shows up in `clock_gaps`. The cutoff still uses the full wait. Older records without a second clock count toward `awake_time_unknown`. Awake time includes any other work the Mac did while waiting.

By default, two consecutive identical errors stop a live run. With `--apple --count-apple-errors` the benchmark records each failure and continues to the end. It still exits with an error if any request failed. The switch only works for Apple Intelligence.

Use `--reverse-tabs` to give a model the same pages in reverse order. Each label, new-tab flag and optional match follows its page. Use a fresh output file for this run. Compare scores from the two orders separately because the input digests differ.

The comparison uses only cases present for every model. It keeps the first result for each model and case in the files you provide, in argument order. A failure or an answer later than the cutoff counts as missing every expected connection. A failed request never counts as an exact answer. Median and p95 cover usable answers only. The output lists the timeouts in each run.

The attempt counts cover every case in the selected files, including cases outside the comparison. If a resumed journal contains a copy of an earlier result, the script counts it once and reports the extra copy under `duplicate_records`. Two records must match in every field, including elapsed time, to count as copies. You can still see the total number of failed attempts after allowing retries.

- To compare eventual answers, supply first attempts followed by retries, then add `--replace-errors --cutoff 600`. A successful answer always stands, even when its score is poor.
- To compare prompts on the same model, label each run separately and add `--separate-labels`.
- To see a single set, add `--dataset holdout`. Review the common case IDs and extra case counts before quoting totals.

## What counts as a match

Tabfold checks model suggestions with its production planner first. A correct connection is a pair of tabs that belong in the same new group, or a tab matched to the right existing destination. Destination numbers are negative. Tabs marked as optional in an example don't affect its score.

A group of four tabs has six pairs. Large groups therefore carry more weight. Check the exact sidebar count alongside precision (the share of predicted links that were right), recall (the share of expected links found) and F1 (their harmonic mean). A model can have high precision by leaving almost everything loose. These scores measure membership. They don't grade group names, icons or the usefulness of a label to a particular person.

## Stress tests and timing

These commands use fake windows, a simulated clock and a scripted model. They don't consume an AI allowance. The first command runs five kinds of history. The browsing seed also controls the test that undoes groups in different orders. To replay a failure, set the relevant start to the reported seed and the count to one.

```sh
TABFOLD_SESSION_START=1 TABFOLD_SESSIONS=5000 \
TABFOLD_UNDO_START=0 TABFOLD_UNDO_SESSIONS=5000 \
TABFOLD_TOOLS_START=1 TABFOLD_TOOLS_SESSIONS=5000 \
TABFOLD_RULE_START=1 TABFOLD_RULE_SESSIONS=5000 \
    swift test -c release --filter 'BrowsingSimulationTests|UndoStressTests|ToolsSimulationTests|SiteRuleHistoriesTests'

swiftc -swift-version 6 -O -whole-module-optimization -num-threads 3 -parse-as-library \
    Sources/TabfoldCore/*.swift Benchmarks/Performance/Sidebars.swift -o .build/sidebars
.build/sidebars 20 100 1000 2000
```

The timing tool reports median and p95 microseconds per operation over 21 samples after warm-up. It leaves out model calls, browser I/O and fixture construction. Compare equal workloads on the same Mac and check the result column before comparing times.
