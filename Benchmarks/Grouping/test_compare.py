"""Small offline examples of interrupted and resumed benchmark runs."""
import io
import json
import unittest
from unittest.mock import patch

from compare import compare


def row(name="A", case="one", seconds=3, error=None, correct=1, wrong=0, missed=0, **fields):
    return dict(dict(model=name, dataset="test", id=case, label="baseline", digest=case,
                     seconds=seconds, timeout=90, expected=[[1, 2]], error=error,
                     score=dict(correct=correct, wrong=wrong, missed=missed)), **fields)


def comparison(*journals, **options):
    def read(i, **kwargs):
        return io.StringIO("".join(json.dumps(r) + "\n" for r in journals[i]))
    with patch("builtins.open", side_effect=read):
        return compare(range(len(journals)), **options)["results"]


class ComparisonTests(unittest.TestCase):
    def test_copied_journals_are_not_retries(self):
        original = row(error="busy", correct=0, missed=1)
        copied = dict(reversed(list(original.items())))
        attempts = [[original], [copied, row(seconds=7)], [original, row(seconds=7)]]
        first = comparison(*attempts)["A"]
        self.assertEqual((first["attempts"], first["failed_attempts"], first["repeats"]), (2, 1, 1))
        self.assertEqual((first["duplicate_records"], first["errors"], first["exact"]), (3, 1, 0))
        second = comparison(*attempts, retry=True)["A"]
        self.assertEqual((second["errors"], second["failed_attempts"], second["exact"]), (0, 1, 1))

    def test_failure_on_an_empty_sidebar_cannot_earn_an_exact_match(self):
        empty = row(case="nothing", correct=0, expected=[], error="quota")
        result = comparison([row(), empty])["A"]
        self.assertEqual((result["f1"], result["exact"], result["errors"]), (100, 1, 1))

    def test_a_better_retry_never_erases_an_imperfect_valid_answer(self):
        first = row(correct=0, wrong=2, missed=1)
        result = comparison([first], [row(seconds=5)], retry=True)["A"]
        self.assertEqual((result["wrong"], result["correct"], result["median"]), (2, 0, 3))

    def test_usage_limits_and_late_answers_count_even_if_they_would_have_been_right(self):
        data = [row(seconds=312, timeout=600), row(case="two", error="quota", correct=0, missed=1)]
        cutoff = comparison(data)["A"]
        self.assertEqual((cutoff["errors"], cutoff["missed"], cutoff["late"]), (2, 2, 1))
        self.assertIsNone(cutoff["median"])
        eventual = comparison(data, seconds=600)["A"]
        self.assertEqual((eventual["errors"], eventual["correct"], eventual["median"]), (1, 1, 312))

    def test_the_table_scores_only_cases_all_models_tried(self):
        runs = comparison([row(), row(case="extra", error="quota")], [row("B")])
        self.assertEqual((runs["A"]["cases"], runs["B"]["cases"]), (1, 1))
        self.assertEqual((runs["A"]["extra_cases"], runs["A"]["errors"], runs["A"]["failed_attempts"]), (1, 0, 1))

    def test_changes_to_inputs_or_destinations_prevent_comparison(self):
        for changed in [row("B", digest="different"), row("B", expected=[[-1, 2]])]:
            with self.assertRaisesRegex(ValueError, "Different inputs"):
                comparison([row()], [changed])

    def test_invalid_times_and_unmatched_cases_are_rejected(self):
        for value in [-1, float("nan"), float("inf")]:
            with self.assertRaisesRegex(ValueError, "Invalid duration"):
                comparison([row(seconds=value)])
        with self.assertRaisesRegex(ValueError, "no cases in common"):
            comparison([row()], [row("B", case="elsewhere")])

    def test_labels_separate_different_prompts(self):
        runs = comparison([row(), row(label="improved", seconds=2)], separate_labels=True)
        self.assertEqual(set(runs), {"A / baseline", "A / improved"})

    def test_sleeping_does_not_extend_the_limit_and_older_measurements_stay_unknown(self):
        no_clock = row(case="old")
        gap = row(seconds=305, awakeSeconds=43)
        short = row(case="brief", seconds=7, awakeSeconds=6.99)
        result = comparison([gap, short, no_clock])["A"]
        self.assertEqual((result["clock_gaps"], result["awake_time_unknown"]), (1, 1))
        self.assertEqual((result["late"], result["exact"], result["median"]), (1, 2, 5))
        with self.assertRaisesRegex(ValueError, "Invalid awake duration"):
            comparison([row(seconds=1, awakeSeconds=2)])


if __name__ == "__main__":
    unittest.main()
