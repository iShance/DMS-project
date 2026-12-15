"""Deep learning comparison: a feed-forward neural network (multilayer perceptron).

The network is evaluated with exactly the protocol of notebook 02 (src.mining.helpers.evaluate):
train 1990-2007 with forward-chaining cross-validation, decision threshold chosen on the CV
predictions only, one test on 2008-2013. Because a neural network depends on its random
initialisation, every feature set is run with several seeds and the mean and standard deviation
are reported. The production model stays the one with the best CV ROC-AUC (Random Forest on
set F, src.mining.score), and the network is compared with it on every feature set.

Run from the project root (reads data/exports/ml_dataset.csv, rebuilt if missing):
    python -m src.mining.deep_model            all six feature sets, 5 seeds each
    python -m src.mining.deep_model --quick    feature sets C and F, 2 seeds

Writes reports/tables/deep_learning_runs.csv (one row per set x seed),
reports/tables/deep_learning_results.csv (mean and SD per set) and
reports/figures/fig18_deep_learning_vs_bagging.png.
"""

from __future__ import annotations

import argparse
import time
import warnings

import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
from sklearn.exceptions import ConvergenceWarning
from sklearn.neural_network import MLPClassifier
from sklearn.pipeline import Pipeline

from src import config as cfg
from src.mining import helpers as mn
from src.mining import plotting as viz
from src.mining.data import load_ml_dataset
from src.mining.score import IMPROVED_MODEL

TABLES_DIR = cfg.PROJECT_ROOT / "reports" / "tables"
MODEL_NAME = "Neural network (MLP 64-32)"
SEEDS = (42, 43, 44, 45, 46)
METRICS = ["Accuracy", "Precision", "Recall", "F1", "ROC-AUC", "PR-AUC"]


def make_mlp(numeric: list[str], categorical: list[str], seed: int) -> Pipeline:
    """Scaled numeric + one-hot categorical inputs -> 64 -> 32 ReLU units -> sigmoid output."""
    return Pipeline([
        ("prep", mn.preprocessor(numeric, categorical, scale=True)),
        ("model", MLPClassifier(
            hidden_layer_sizes=(64, 32), activation="relu", solver="adam",
            alpha=1e-3,                 # L2 penalty
            batch_size=256, learning_rate_init=1e-3, max_iter=300,
            early_stopping=True, validation_fraction=0.15, n_iter_no_change=15,
            random_state=seed)),
    ])


def run(sets: list[str], seeds: tuple[int, ...]) -> pd.DataFrame:
    df = mn.prepare(load_ml_dataset())
    train, test = mn.split_train_test(df)
    rows = []
    for name in sets:
        num, cat = mn.FEATURE_SETS[name]
        for seed in seeds:
            t0 = time.time()
            with warnings.catch_warnings():
                warnings.simplefilter("ignore", ConvergenceWarning)
                res = mn.evaluate(make_mlp(num, cat, seed), train, test, num + cat)
            mlp = res["model"].named_steps["model"]
            row = {"feature_set": name, "model": MODEL_NAME, "seed": seed, "threshold": res["threshold"],
                   "epochs": mlp.n_iter_, "parameters": sum(w.size for w in mlp.coefs_) + sum(b.size for b in mlp.intercepts_),
                   "seconds": round(time.time() - t0, 1)}
            row.update({f"CV {k}": v for k, v in res["cv"].items()})
            row.update({f"Test {k}": v for k, v in res["test"].items()})
            rows.append(row)
            print(f"{name:<36} seed {seed}: CV ROC-AUC {row['CV ROC-AUC']:.3f}  test ROC-AUC "
                  f"{row['Test ROC-AUC']:.3f}  PR-AUC {row['Test PR-AUC']:.3f}  ({row['seconds']} s)")
    return pd.DataFrame(rows)


def summarise(runs: pd.DataFrame) -> pd.DataFrame:
    cols = ["threshold", "epochs"] + [f"CV {m}" for m in METRICS] + [f"Test {m}" for m in METRICS]
    g = runs.groupby("feature_set", sort=False)[cols]
    out = g.mean().add_suffix(" mean").join(g.std().add_suffix(" sd"))
    out.insert(0, "seeds", runs.groupby("feature_set", sort=False).size())
    out.insert(0, "model", MODEL_NAME)
    return out.reset_index()


def plot(summary: pd.DataFrame) -> None:
    viz.apply_style()
    ref = pd.read_csv(TABLES_DIR / "classification_results.csv")
    prod = ref[ref.model == IMPROVED_MODEL].set_index("feature_set")
    sets = list(summary.feature_set)
    x = np.arange(len(sets))
    fig, axes = plt.subplots(1, 2, figsize=(11, 4))
    for ax, metric in zip(axes, ["ROC-AUC", "PR-AUC"]):
        ax.bar(x - 0.2, prod.loc[sets, f"Test {metric}"], width=0.38, color=viz.SERIES[0],
               label=f"{IMPROVED_MODEL} (production)")
        ax.bar(x + 0.2, summary[f"Test {metric} mean"], width=0.38, yerr=summary[f"Test {metric} sd"].fillna(0),
               color=viz.SERIES[1], ecolor=viz.INK_2, capsize=3, label=f"{MODEL_NAME}, mean ± SD")
        ax.set_xticks(x)
        ax.set_xticklabels([s.split(".")[0] for s in sets])
        ax.set_xlabel("feature set")
        ax.set_title(f"Test {metric} (2008-2013)")
        ax.set_ylim(0.5 if metric == "ROC-AUC" else 0, None)
    axes[0].legend(loc="upper left")
    fig.tight_layout()
    viz.save(fig, "fig18_deep_learning_vs_bagging")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--quick", action="store_true", help="sets C and E, 2 seeds")
    args = parser.parse_args()
    all_sets = list(mn.FEATURE_SETS)
    sets = [all_sets[2], all_sets[-1]] if args.quick else all_sets
    seeds = SEEDS[:2] if args.quick else SEEDS
    runs = run(sets, seeds)
    summary = summarise(runs)
    TABLES_DIR.mkdir(parents=True, exist_ok=True)
    runs.to_csv(TABLES_DIR / "deep_learning_runs.csv", index=False)
    summary.to_csv(TABLES_DIR / "deep_learning_results.csv", index=False)
    plot(summary)
    with pd.option_context("display.float_format", "{:.3f}".format, "display.width", 160):
        print(summary[["feature_set", "seeds", "CV ROC-AUC mean", "Test ROC-AUC mean", "Test ROC-AUC sd",
                       "Test PR-AUC mean", "Test Recall mean", "Test Precision mean"]].to_string(index=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
