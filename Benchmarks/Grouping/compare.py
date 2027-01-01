#!/usr/bin/env python3
"""Compare matching synthetic cases only. Supply journals in chronological order."""
import argparse
import collections
import json
import math
import statistics
import sys


def percent(hits, total):
    return round(100 * hits / total, 2) if total else None


def summarize(rows, seconds):
    correct = wrong = missed = failures = late = exact = 0
    sleep_gaps = unmeasured = 0
    times = []
    for row in rows:
        score = row["score"]
        elapsed = row["seconds"]
        awake = row.get("awakeSeconds")
        if awake is None:
            unmeasured += 1
        elif not math.isfinite(awake) or awake < 0 or awake > elapsed + 0.01:
            raise ValueError("Invalid awake duration")
        elif elapsed - awake >= 0.5:
            sleep_gaps += 1
        if row.get("error") or elapsed > seconds:
            failures += 1
            late += int(not row.get("error"))
            missed += score["correct"] + score["missed"]
        else:
            times.append(elapsed)
            correct += score["correct"]
            wrong += score["wrong"]
            missed += score["missed"]
            exact += int(not (score["wrong"] or score["missed"]))
    times.sort()
    return dict(cases=len(rows), exact=exact, errors=failures, late=late,
                clock_gaps=sleep_gaps, awake_time_unknown=unmeasured,
                correct=correct, wrong=wrong, missed=missed,
                precision=percent(correct, correct + wrong),
                recall=percent(correct, correct + missed),
                f1=percent(2 * correct, 2 * correct + wrong + missed),
                median=round(statistics.median(times), 2) if times else None,
                p95=round(times[math.ceil(0.95 * len(times)) - 1], 2) if times else None,
                longest=round(times[-1], 2) if times else None)


def compare(paths, seconds=90, retry=False, separate_labels=False, dataset=None):
    runs = collections.defaultdict(dict)
    truth, retries = {}, collections.Counter()
    attempts = collections.defaultdict(set)
    copies = collections.Counter()
    failed_attempts = collections.Counter()
    for path in paths:
        with open(path, encoding="utf8") as stream:
            for line in stream:
                record = json.loads(line)
                if dataset and dataset != record["dataset"]:
                    continue
                key = (record["dataset"], record["id"])
                signature = (record["digest"], record["expected"])
                if truth.setdefault(key, signature) != signature:
                    raise ValueError(f"Different inputs or scoring for {key}")
                model = record["model"]
                if separate_labels:
                    model += " / " + record["label"]
                elapsed = record["seconds"]
                if not (math.isfinite(elapsed) and elapsed >= 0):
                    raise ValueError(f"Invalid duration for {key}")
                # A resumed journal may include the previous run's records.
                # Count one copy of each complete observation, including its
                # full-precision duration. A different answer is a new attempt.
                observation = json.dumps(record, sort_keys=True, separators=(",", ":"))
                if observation in attempts[model]:
                    copies[model] += 1
                    continue
                attempts[model].add(observation)
                if record.get("error"):
                    failed_attempts[model] += 1
                previous = runs[model].get(key)
                if previous is not None:
                    retries[model] += 1
                    if not retry or not previous.get("error"):
                        continue
                runs[model][key] = record
    if not runs:
        raise ValueError("No matching runs")
    common = sorted(set.intersection(*(set(run) for run in runs.values())))
    if not common:
        raise ValueError("These runs have no cases in common")
    summary = {}
    for name, run in sorted(runs.items()):
        rows = [run[case] for case in common]
        summary[name] = dict(**summarize(rows, seconds), extra_cases=len(run) - len(common),
                             attempts=len(attempts[name]), failed_attempts=failed_attempts[name],
                             repeats=retries[name], duplicate_records=copies[name],
                             timeouts=sorted({row["timeout"] for row in rows}))
    return dict(cutoff=seconds, replace_errors=retry, cases=common, results=summary)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("journals", nargs="+")
    parser.add_argument("--cutoff", type=int, default=90, choices=[45, 90, 600])
    parser.add_argument("--replace-errors", action="store_true",
                        help="Use a later attempt only for failed cases. Never replace a valid answer.")
    parser.add_argument("--separate-labels", action="store_true", help="Compare variants of the same model.")
    parser.add_argument("--dataset")
    args = parser.parse_args()
    try:
        result = compare(args.journals, args.cutoff, args.replace_errors, args.separate_labels, args.dataset)
    except (OSError, ValueError, TypeError, KeyError) as exc:
        sys.exit(str(exc))
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
