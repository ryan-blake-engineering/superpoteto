"""Copy what each eval run left behind, and roll runs up into per-case figures."""
import pathlib
import shutil
import statistics
from collections import defaultdict

HARNESS_DIR = ".claude"


def copy_workspace(src, dest):
    """Copy a run's workspace to `dest`, leaving out the eval harness's root `.claude/` folder."""
    src = pathlib.Path(src)

    def ignore_root_harness(directory, names):
        return [HARNESS_DIR] if pathlib.Path(directory) == src and HARNESS_DIR in names else []

    shutil.copytree(src, dest, symlinks=True, ignore=ignore_root_harness)
    return pathlib.Path(dest)


def _median(values):
    present = [v for v in values if v is not None]
    return statistics.median(present) if present else None


def aggregate(rows):
    """Per-case run counts, passes, errors, and medians over runs that did not error."""
    by_case = defaultdict(list)
    for row in rows:
        by_case[row["case"]].append(row)
    summary = {}
    for case, runs in by_case.items():
        ok = [r for r in runs if not r.get("error")]
        summary[case] = {
            "runs": len(runs),
            "passed": sum(1 for r in runs if r.get("check_passed")),
            "errors": len(runs) - len(ok),
            "median_peak_context": _median(r.get("peak_context") for r in ok),
            "median_cost_usd": _median(r.get("total_cost_usd") for r in ok),
            "median_turns": _median(r.get("num_turns") for r in ok),
        }
    return summary
