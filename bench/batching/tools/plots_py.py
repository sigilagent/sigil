"""Plots for a batch-size sweep: tokens vs accuracy and latency vs accuracy, per K.

    python3 bench/batching/tools/plots_py.py <sweep.csv> [out_dir]

Writes tokens_vs_accuracy.png and latency_vs_accuracy.png (default: next to the
CSV). One panel per (program, list size): one dot per K at (mean cost per run,
mean pass rate), with min-max bars over the runs, joined in K order so the path
from K = 1 (per-item baseline) to K = all reads left to right.

Run with the system python3, not jac: matplotlib is a plotting dependency of this
bench only, and jac's bundled runtime does not carry it (adding it to jac.toml
would give Sigil a heavy dependency for a report figure).

Encoding (data-viz method): K is ORDINAL, so it is one hue, light to dark as K
grows (the reference palette's blue ramp, steps 250 -> 700; on a light surface an
ordinal ramp starts no lighter than step 250). Every dot is also labelled "K=..."
in text ink and there is one legend, so identity never rests on color alone.
Grid and axes recede; values and labels use text colors, never the series color.
"""

import csv
import sys
import os
import textwrap
from collections import defaultdict

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
from matplotlib.lines import Line2D  # noqa: E402

# reference palette (light): surface, text, recessive chrome, ordinal blue ramp
SURFACE = "#fcfcfb"
TEXT_PRIMARY = "#0b0b0b"
TEXT_SECONDARY = "#52514e"
MUTED = "#898781"
GRID = "#e1e0d9"
AXIS = "#c3c2b7"
RAMP = ["#86b6ef", "#5598e7", "#2a78d6", "#1c5cab", "#0d366b"]  # steps 250, 350, 450, 550, 700


def k_order(k):
    s = str(k).strip().lower()
    if s == "all":
        return 10 ** 9
    return int(s) if s.isdigit() else 10 ** 9 - 1


def load(path):
    with open(path, newline="", encoding="utf-8") as fh:
        return list(csv.DictReader(fh))


def num(v, default=0.0):
    try:
        return float(v)
    except (TypeError, ValueError):
        return default


def aggregate(rows):
    """{(program, size): {k: dict(acc, acc_lo, acc_hi, tokens, latency, runs)}}"""
    groups = defaultdict(lambda: defaultdict(list))
    for r in rows:
        groups[(r["program"], int(r["size"]))][r["k"]].append(r)
    out = {}
    for key, by_k in groups.items():
        out[key] = {}
        for k, rs in by_k.items():
            accs = [num(x["accuracy"]) for x in rs if x.get("accuracy", "") != ""]
            out[key][k] = {
                "acc": sum(accs) / len(accs) if accs else None,
                "acc_lo": min(accs) if accs else None,
                "acc_hi": max(accs) if accs else None,
                "tokens": sum(num(x["prompt_tokens"]) + num(x["completion_tokens"]) for x in rs) / len(rs),
                "latency": sum(num(x["latency_s"]) for x in rs) / len(rs),
                "runs": len(rs),
            }
    return out


def style_axes(ax):
    ax.set_facecolor(SURFACE)
    ax.grid(True, color=GRID, linewidth=0.8)
    ax.set_axisbelow(True)
    for side in ("top", "right"):
        ax.spines[side].set_visible(False)
    for side in ("left", "bottom"):
        ax.spines[side].set_color(AXIS)
    ax.tick_params(colors=MUTED, labelsize=8)


def color_for(k, ks):
    i = ks.index(k)
    if len(ks) <= len(RAMP):
        # spread the ks over the ramp so the darkest step is always the largest K
        idx = round(i * (len(RAMP) - 1) / max(1, len(ks) - 1))
        return RAMP[idx]
    return RAMP[min(i, len(RAMP) - 1)]


def place_labels(ax, groups):
    """Label each group's dot above or below it, whichever side is free; return the labels.

    Runs once the layout is set, so data coordinates convert to the points the
    labels are measured in. Groups go left to right; a label takes a side where
    it overlaps no label already placed, alternating when both are free. When
    neither is, it takes the side where it overlaps least. (Alternating by position
    alone collided when a dot at another height sat between two neighbours.)
    """
    to_pt = 72.0 / ax.figure.dpi
    placed = {"above": [], "below": []}   # (start, end) in points of the labels on each side

    def overlap(side, a, b):
        return sum(max(0.0, min(b, e) + 3 - max(a, s)) for s, e in placed[side])

    flip = 0
    out = []
    for g in sorted(groups, key=lambda g: (g["x"], g["y"])):
        text = "K=" + ", ".join(g["names"])
        a = ax.transData.transform((g["x"], g["y"]))[0] * to_pt + 5
        b = a + 4.3 * len(text)   # ~4.3 pt per character at 7.5 pt
        free = [side for side in ("above", "below") if overlap(side, a, b) <= 0]
        if len(free) == 2:
            side = ("above", "below")[flip % 2]
            flip += 1
        elif free:
            side = free[0]
        else:
            side = min(("above", "below"), key=lambda sd: overlap(sd, a, b))
        placed[side].append((a, b))
        out.append(ax.annotate(text, (g["x"], g["y"]), textcoords="offset points",
                               xytext=(5, 7) if side == "above" else (5, -14), fontsize=7.5, color=TEXT_SECONDARY))
    return out


def plot(agg, metric, xlabel, title, path, note):
    programs = sorted({p for (p, _) in agg})
    sizes = sorted({n for (_, n) in agg})
    ks = sorted({k for v in agg.values() for k in v}, key=k_order)
    width = max(3.6 * len(sizes), 6.4)
    note_lines = textwrap.wrap(note, width=int(width * 15)) if note else []
    height = 3.0 * len(programs) + 0.95 + 0.17 * len(note_lines)
    fig, axes = plt.subplots(len(programs), len(sizes), figsize=(width, height), squeeze=False, facecolor=SURFACE)
    pending = []   # (axes, label groups), placed once the layout is final
    for ri, prog in enumerate(programs):
        for ci, n in enumerate(sizes):
            ax = axes[ri][ci]
            style_axes(ax)
            by_k = agg.get((prog, n), {})
            pts = [(k, by_k[k]) for k in ks if k in by_k and by_k[k]["acc"] is not None]
            if pts:
                # the path from K=1 to K=all, in K order (auxiliary: thin, recessive)
                ax.plot([a[metric] for _, a in pts], [a["acc"] for _, a in pts], color=AXIS, linewidth=1.2, zorder=1)
                xmax = max(a[metric] for _, a in pts) or 1.0
                groups = []   # dots close enough that their labels would collide share one label
                for k, a in pts:
                    c = color_for(k, ks)
                    ax.errorbar(a[metric], a["acc"], yerr=[[a["acc"] - a["acc_lo"]], [a["acc_hi"] - a["acc"]]],
                                fmt="none", ecolor=c, elinewidth=1.5, capsize=0, zorder=2)
                    ax.scatter([a[metric]], [a["acc"]], s=72, color=c, edgecolors=SURFACE, linewidths=2, zorder=3)
                    for g in groups:
                        if abs(g["x"] - a[metric]) < 0.06 * xmax and abs(g["y"] - a["acc"]) < 0.04:
                            g["names"].append(k)
                            break
                    else:
                        groups.append({"x": a[metric], "y": a["acc"], "names": [k]})
                pending.append((ax, groups))
                ax.set_xlim(0, xmax * 1.15)
            ax.set_ylim(-0.02, 1.08)
            if not pts:
                ax.set_xlim(left=0)
            ax.set_title(f"{prog}, {n} items", fontsize=9, color=TEXT_PRIMARY, loc="left")
            if ci == 0:
                ax.set_ylabel("pass rate (mean; bar = min–max)", fontsize=8, color=TEXT_SECONDARY)
            if ri == len(programs) - 1:
                ax.set_xlabel(xlabel, fontsize=8, color=TEXT_SECONDARY)
    handles = [Line2D([0], [0], marker="o", linestyle="", markersize=7, markerfacecolor=color_for(k, ks),
                      markeredgecolor=SURFACE, markeredgewidth=1.5, label="K = " + k) for k in ks]
    # title on its own line, the legend on the line below it, the note at the foot
    fig.suptitle(title, x=0.01, y=1 - 0.12 / height, ha="left", va="top", fontsize=11, color=TEXT_PRIMARY)
    fig.legend(handles=handles, loc="upper left", ncol=len(ks), frameon=False, fontsize=8,
               labelcolor=TEXT_SECONDARY, bbox_to_anchor=(0.0, 1 - 0.42 / height))
    if note_lines:
        fig.text(0.01, 0.06 / height, "\n".join(note_lines), fontsize=7.5, color=MUTED, ha="left", va="bottom")
    rect = (0, (0.12 + 0.17 * len(note_lines)) / height, 1, 1 - 0.8 / height)
    fig.tight_layout(rect=rect)
    # Labels are placed against the current layout; the layout then makes room for
    # them (a label near a panel's right edge shrinks the panels, as it should), and
    # a second pass re-places them against that final layout.
    labels = []
    for _ in range(2):
        for t in labels:
            t.remove()
        labels = [t for ax, groups in pending for t in place_labels(ax, groups)]
        fig.tight_layout(rect=rect)
    fig.savefig(path, dpi=150, facecolor=SURFACE)
    plt.close(fig)


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    csv_path = os.path.abspath(argv[1])
    out_dir = os.path.abspath(argv[2]) if len(argv) > 2 else os.path.dirname(csv_path)
    os.makedirs(out_dir, exist_ok=True)
    rows = load(csv_path)
    if not rows:
        print("empty sweep CSV: " + csv_path)
        return 1
    agg = aggregate(rows)
    dry = any((r.get("mode") or "") == "dry" for r in rows)
    est = any(str(r.get("tokens_estimated")) == "True" for r in rows)
    note = ""
    if dry:
        note = ("DRY RUN (KeyedMock): pass rate is 1.0 by construction and latency is mock latency; "
                "only calls and token ESTIMATES are meaningful. Live sweep numbers replace this figure.")
    elif est:
        note = "Token counts are estimates."
    t = os.path.join(out_dir, "tokens_vs_accuracy.png")
    l = os.path.join(out_dir, "latency_vs_accuracy.png")
    plot(agg, "tokens", "tokens per run (prompt + completion" + (", estimated)" if est else ")"),
         "Tokens vs accuracy per batch size K", t, note)
    plot(agg, "latency", "latency per run (s, run() wall clock)", "Latency vs accuracy per batch size K", l, note)
    print("wrote " + t)
    print("wrote " + l)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
