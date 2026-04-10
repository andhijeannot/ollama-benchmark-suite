#!/usr/bin/env python3
"""
Ollama Benchmark Scorer
=======================
Reads raw benchmark results and produces scored rankings per model/category.

Usage:
    python3 scripts/score.py --run-dir results/run_20260316_120000
    python3 scripts/score.py --run-dir results/run_20260316_120000 --format markdown
    python3 scripts/score.py --compare results/run_A results/run_B

Output:
    - Scored JSON report in the run directory
    - Console table or markdown summary
    - Per-model, per-category breakdown
"""

import argparse
import json
import os
import re
import sys
from pathlib import Path
from dataclasses import dataclass, field, asdict
from typing import Optional


@dataclass
class PromptScore:
    model: str
    prompt_id: str
    category: str
    # Quality signals (0-10 from eval criteria)
    quality_score: float = 0.0
    quality_max: float = 10.0
    signals_matched: list = field(default_factory=list)
    signals_missed: list = field(default_factory=list)
    # Performance metrics
    tokens_generated: int = 0
    tokens_per_second: float = 0.0
    elapsed_ms: int = 0
    response_length: int = 0
    # Status
    status: str = "ok"
    error: str = ""


@dataclass
class ModelSummary:
    model: str
    total_score: float = 0.0
    max_possible: float = 0.0
    score_pct: float = 0.0
    avg_tok_per_sec: float = 0.0
    avg_elapsed_ms: float = 0.0
    total_tokens: int = 0
    prompts_completed: int = 0
    prompts_failed: int = 0
    category_scores: dict = field(default_factory=dict)
    prompt_scores: list = field(default_factory=list)


def load_prompts(project_dir: Path) -> dict:
    """Load the prompts.json benchmark definitions."""
    prompts_file = project_dir / "benchmarks" / "prompts.json"
    with open(prompts_file) as f:
        return json.load(f)


def load_run_results(run_dir: Path) -> list[dict]:
    """Load all raw result files from a benchmark run."""
    raw_dir = run_dir / "raw"
    results = []
    if not raw_dir.exists():
        return results
    for f in sorted(raw_dir.glob("*.json")):
        with open(f) as fh:
            results.append(json.load(fh))
    return results


def signal_check(response: str, signal: str) -> bool:
    """
    Heuristic check: does the response contain evidence of a scoring signal?
    Uses keyword extraction from the signal description.
    """
    response_lower = response.lower()
    signal_lower = signal.lower()

    # Extract key technical terms from the signal
    # Remove common words to focus on technical content
    stop_words = {
        "the", "a", "an", "and", "or", "but", "in", "on", "at", "to", "for",
        "of", "with", "by", "from", "is", "are", "was", "were", "be", "been",
        "has", "have", "had", "do", "does", "did", "will", "would", "could",
        "should", "may", "might", "must", "shall", "can", "not", "no", "yes",
        "that", "this", "these", "those", "it", "its", "they", "them", "their",
        "we", "us", "our", "you", "your", "he", "she", "him", "her", "his",
        "what", "which", "who", "whom", "when", "where", "why", "how",
        "all", "each", "every", "both", "few", "more", "most", "other", "some",
        "such", "only", "same", "so", "than", "too", "very", "just", "because",
        "as", "if", "then", "else", "while", "about", "up", "out", "into",
        "through", "during", "before", "after", "above", "below", "between",
        "under", "again", "further", "once", "here", "there", "any",
        "using", "use", "set", "proper", "correct", "correctly", "properly",
        "based", "type", "value", "mentions", "suggests", "provides", "includes",
        "complete", "shows", "uses",
    }

    # Extract meaningful terms (2+ chars, not stop words)
    terms = re.findall(r'[a-z][a-z0-9_.\-/]+', signal_lower)
    key_terms = [t for t in terms if t not in stop_words and len(t) > 2]

    if not key_terms:
        return False

    # Require at least 40% of key terms to be present
    matches = sum(1 for term in key_terms if term in response_lower)
    threshold = max(1, len(key_terms) * 0.4)

    return matches >= threshold


def score_prompt(result: dict, prompts_data: dict) -> PromptScore:
    """Score a single prompt result against its evaluation criteria."""
    score = PromptScore(
        model=result["model"],
        prompt_id=result["prompt_id"],
        category=result["category"],
        status=result.get("status", "error"),
        error=result.get("error", ""),
        tokens_generated=result.get("tokens_generated", 0),
        tokens_per_second=result.get("tokens_per_second", 0.0),
        elapsed_ms=result.get("elapsed_ms", 0),
        response_length=result.get("response_length", 0),
    )

    if score.status != "ok":
        return score

    # Find the eval criteria for this prompt
    category_data = prompts_data["categories"].get(result["category"], {})
    prompt_def = None
    for p in category_data.get("prompts", []):
        if p["id"] == result["prompt_id"]:
            prompt_def = p
            break

    if not prompt_def or "eval" not in prompt_def:
        return score

    eval_def = prompt_def["eval"]
    score.quality_max = eval_def.get("max_score", 10)
    response = result.get("response", "")

    for criterion in eval_def.get("criteria", []):
        signal = criterion["signal"]
        points = criterion["points"]

        if signal_check(response, signal):
            score.quality_score += points
            score.signals_matched.append(signal)
        else:
            score.signals_missed.append(signal)

    return score


def score_run(run_dir: Path, project_dir: Path) -> dict[str, ModelSummary]:
    """Score all results in a benchmark run."""
    prompts_data = load_prompts(project_dir)
    results = load_run_results(run_dir)
    category_weights = {
        cat: data.get("weight", 0)
        for cat, data in prompts_data["categories"].items()
    }

    # Group by model
    model_summaries: dict[str, ModelSummary] = {}

    for result in results:
        model = result["model"]
        if model not in model_summaries:
            model_summaries[model] = ModelSummary(model=model)

        summary = model_summaries[model]
        ps = score_prompt(result, prompts_data)
        summary.prompt_scores.append(ps)

        if ps.status == "ok":
            summary.prompts_completed += 1
            summary.total_score += ps.quality_score
            summary.max_possible += ps.quality_max
            summary.total_tokens += ps.tokens_generated

            # Category tracking
            cat = ps.category
            if cat not in summary.category_scores:
                summary.category_scores[cat] = {
                    "score": 0, "max": 0, "count": 0,
                    "avg_tok_per_sec": 0, "total_tok_per_sec": 0,
                }
            summary.category_scores[cat]["score"] += ps.quality_score
            summary.category_scores[cat]["max"] += ps.quality_max
            summary.category_scores[cat]["count"] += 1
            summary.category_scores[cat]["total_tok_per_sec"] += ps.tokens_per_second
        else:
            summary.prompts_failed += 1

    # Compute aggregates
    for summary in model_summaries.values():
        ok_scores = [ps for ps in summary.prompt_scores if ps.status == "ok"]
        if ok_scores:
            summary.avg_tok_per_sec = round(
                sum(ps.tokens_per_second for ps in ok_scores) / len(ok_scores), 2
            )
            summary.avg_elapsed_ms = round(
                sum(ps.elapsed_ms for ps in ok_scores) / len(ok_scores), 0
            )
        if summary.max_possible > 0:
            summary.score_pct = round(
                (summary.total_score / summary.max_possible) * 100, 1
            )

        # Category percentages
        for cat, data in summary.category_scores.items():
            if data["max"] > 0:
                data["score_pct"] = round((data["score"] / data["max"]) * 100, 1)
            else:
                data["score_pct"] = 0
            if data["count"] > 0:
                data["avg_tok_per_sec"] = round(
                    data["total_tok_per_sec"] / data["count"], 2
                )

    return model_summaries


def compute_weighted_score(summary: ModelSummary, prompts_data: dict) -> float:
    """Compute weighted overall score using category weights."""
    category_weights = {
        cat: data.get("weight", 0)
        for cat, data in prompts_data["categories"].items()
    }
    weighted_total = 0.0
    weight_sum = 0.0

    for cat, data in summary.category_scores.items():
        w = category_weights.get(cat, 0)
        if w > 0 and data["max"] > 0:
            weighted_total += (data["score"] / data["max"]) * w
            weight_sum += w

    if weight_sum > 0:
        return round((weighted_total / weight_sum) * 100, 1)
    return 0.0


def format_table(summaries: dict[str, ModelSummary], prompts_data: dict) -> str:
    """Format results as a console-friendly table."""
    lines = []
    lines.append("")
    lines.append("=" * 100)
    lines.append("OLLAMA BENCHMARK RESULTS")
    lines.append("=" * 100)
    lines.append("")

    # Overall ranking
    ranked = sorted(
        summaries.values(),
        key=lambda s: compute_weighted_score(s, prompts_data),
        reverse=True,
    )

    lines.append(f"{'Rank':<6}{'Model':<30}{'Weighted %':<12}{'Raw %':<10}{'Tok/s':<10}{'Avg ms':<10}{'Done':<6}{'Fail':<6}")
    lines.append("-" * 90)

    for i, s in enumerate(ranked, 1):
        ws = compute_weighted_score(s, prompts_data)
        lines.append(
            f"{i:<6}{s.model:<30}{ws:<12.1f}{s.score_pct:<10.1f}"
            f"{s.avg_tok_per_sec:<10.1f}{s.avg_elapsed_ms:<10.0f}"
            f"{s.prompts_completed:<6}{s.prompts_failed:<6}"
        )

    # Per-category breakdown
    categories = set()
    for s in summaries.values():
        categories.update(s.category_scores.keys())

    for cat in sorted(categories):
        lines.append("")
        lines.append(f"--- {cat.upper()} ---")
        lines.append(f"{'Model':<30}{'Score':<12}{'%':<10}{'Tok/s':<10}")
        lines.append("-" * 62)

        cat_ranked = sorted(
            summaries.values(),
            key=lambda s: s.category_scores.get(cat, {}).get("score_pct", 0),
            reverse=True,
        )
        for s in cat_ranked:
            cd = s.category_scores.get(cat, {})
            if cd:
                lines.append(
                    f"{s.model:<30}{cd.get('score', 0):.0f}/{cd.get('max', 0):.0f}"
                    f"{'':>4}{cd.get('score_pct', 0):<10.1f}{cd.get('avg_tok_per_sec', 0):<10.1f}"
                )

    lines.append("")
    return "\n".join(lines)


def format_markdown(summaries: dict[str, ModelSummary], prompts_data: dict, run_dir: Path) -> str:
    """Format results as a markdown report."""
    meta_file = run_dir / "metadata.json"
    meta = {}
    if meta_file.exists():
        with open(meta_file) as f:
            meta = json.load(f)

    lines = []
    lines.append("# Ollama Benchmark Report")
    lines.append("")
    lines.append(f"**Date**: {meta.get('timestamp', 'unknown')}")
    lines.append(f"**System**: {meta.get('cpu', 'unknown')} / {meta.get('ram', 'unknown')}")
    lines.append(f"**Ollama**: {meta.get('ollama_version', 'unknown')}")
    lines.append(f"**Context Window**: {meta.get('num_ctx', 'unknown')}")
    lines.append("")

    # Overall ranking
    ranked = sorted(
        summaries.values(),
        key=lambda s: compute_weighted_score(s, prompts_data),
        reverse=True,
    )

    lines.append("## Overall Ranking")
    lines.append("")
    lines.append("| Rank | Model | Weighted Score | Raw Score | Avg tok/s | Avg Latency | Completed | Failed |")
    lines.append("|------|-------|---------------|-----------|-----------|-------------|-----------|--------|")

    for i, s in enumerate(ranked, 1):
        ws = compute_weighted_score(s, prompts_data)
        lines.append(
            f"| {i} | `{s.model}` | {ws:.1f}% | {s.score_pct:.1f}% | "
            f"{s.avg_tok_per_sec:.1f} | {s.avg_elapsed_ms:.0f}ms | "
            f"{s.prompts_completed} | {s.prompts_failed} |"
        )

    # Category breakdown
    categories = set()
    for s in summaries.values():
        categories.update(s.category_scores.keys())

    lines.append("")
    lines.append("## Category Breakdown")

    for cat in sorted(categories):
        weight = prompts_data["categories"].get(cat, {}).get("weight", 0)
        lines.append("")
        lines.append(f"### {cat.replace('_', ' ').title()} (weight: {weight:.0%})")
        lines.append("")
        lines.append("| Model | Score | % | Avg tok/s |")
        lines.append("|-------|-------|---|-----------|")

        cat_ranked = sorted(
            summaries.values(),
            key=lambda s: s.category_scores.get(cat, {}).get("score_pct", 0),
            reverse=True,
        )
        for s in cat_ranked:
            cd = s.category_scores.get(cat, {})
            if cd:
                lines.append(
                    f"| `{s.model}` | {cd.get('score', 0):.0f}/{cd.get('max', 0):.0f} | "
                    f"{cd.get('score_pct', 0):.1f}% | {cd.get('avg_tok_per_sec', 0):.1f} |"
                )

    # Detailed per-prompt results
    lines.append("")
    lines.append("## Detailed Results")
    lines.append("")

    for s in ranked:
        lines.append(f"### {s.model}")
        lines.append("")
        lines.append("| Prompt | Category | Score | Tokens | tok/s | Latency | Status |")
        lines.append("|--------|----------|-------|--------|-------|---------|--------|")

        for ps in sorted(s.prompt_scores, key=lambda p: p.category):
            status_icon = "pass" if ps.status == "ok" else "FAIL"
            lines.append(
                f"| {ps.prompt_id} | {ps.category} | "
                f"{ps.quality_score:.0f}/{ps.quality_max:.0f} | "
                f"{ps.tokens_generated} | {ps.tokens_per_second:.1f} | "
                f"{ps.elapsed_ms}ms | {status_icon} |"
            )

        # Show missed signals for improvement guidance
        missed = [(ps.prompt_id, sig) for ps in s.prompt_scores for sig in ps.signals_missed]
        if missed:
            lines.append("")
            lines.append(f"<details><summary>Missed signals ({len(missed)})</summary>")
            lines.append("")
            for pid, sig in missed:
                lines.append(f"- **{pid}**: {sig}")
            lines.append("")
            lines.append("</details>")
        lines.append("")

    # Recommendations
    lines.append("## Recommendations")
    lines.append("")

    if ranked:
        best = ranked[0]
        lines.append(f"**Best Overall**: `{best.model}` ({compute_weighted_score(best, prompts_data):.1f}%)")
        lines.append("")

        # Best per category
        for cat in sorted(categories):
            cat_best = max(
                summaries.values(),
                key=lambda s: s.category_scores.get(cat, {}).get("score_pct", 0),
            )
            cd = cat_best.category_scores.get(cat, {})
            lines.append(f"- **Best for {cat}**: `{cat_best.model}` ({cd.get('score_pct', 0):.1f}%)")

        # Fastest model
        fastest = max(summaries.values(), key=lambda s: s.avg_tok_per_sec)
        lines.append(f"- **Fastest**: `{fastest.model}` ({fastest.avg_tok_per_sec:.1f} tok/s)")

    lines.append("")
    return "\n".join(lines)


def save_scored_report(summaries: dict[str, ModelSummary], run_dir: Path):
    """Save the full scored results as JSON."""
    output = {}
    for model, summary in summaries.items():
        output[model] = {
            "model": summary.model,
            "total_score": summary.total_score,
            "max_possible": summary.max_possible,
            "score_pct": summary.score_pct,
            "avg_tok_per_sec": summary.avg_tok_per_sec,
            "avg_elapsed_ms": summary.avg_elapsed_ms,
            "total_tokens": summary.total_tokens,
            "prompts_completed": summary.prompts_completed,
            "prompts_failed": summary.prompts_failed,
            "category_scores": summary.category_scores,
            "prompt_scores": [
                {
                    "prompt_id": ps.prompt_id,
                    "category": ps.category,
                    "quality_score": ps.quality_score,
                    "quality_max": ps.quality_max,
                    "signals_matched": ps.signals_matched,
                    "signals_missed": ps.signals_missed,
                    "tokens_generated": ps.tokens_generated,
                    "tokens_per_second": ps.tokens_per_second,
                    "elapsed_ms": ps.elapsed_ms,
                    "status": ps.status,
                }
                for ps in summary.prompt_scores
            ],
        }

    output_file = run_dir / "scored_results.json"
    with open(output_file, "w") as f:
        json.dump(output, f, indent=2)
    print(f"Scored results saved to {output_file}")


def compare_runs(run_dirs: list[Path], project_dir: Path):
    """Compare multiple benchmark runs side by side."""
    prompts_data = load_prompts(project_dir)
    runs = {}

    for rd in run_dirs:
        summaries = score_run(rd, project_dir)
        meta_file = rd / "metadata.json"
        meta = {}
        if meta_file.exists():
            with open(meta_file) as f:
                meta = json.load(f)
        runs[rd.name] = {"summaries": summaries, "meta": meta}

    print("\n" + "=" * 80)
    print("BENCHMARK COMPARISON")
    print("=" * 80)

    # Show each run's timestamp and top model
    for name, data in runs.items():
        ts = data["meta"].get("timestamp", "unknown")
        ranked = sorted(
            data["summaries"].values(),
            key=lambda s: compute_weighted_score(s, prompts_data),
            reverse=True,
        )
        top = ranked[0] if ranked else None
        top_str = f"{top.model} ({compute_weighted_score(top, prompts_data):.1f}%)" if top else "none"
        print(f"\n  {name} ({ts}): Best = {top_str}")

    # Delta table: models that appear in both runs
    if len(runs) == 2:
        names = list(runs.keys())
        s1, s2 = runs[names[0]]["summaries"], runs[names[1]]["summaries"]
        common_models = set(s1.keys()) & set(s2.keys())

        if common_models:
            print(f"\n{'Model':<30}{'Run 1 %':<12}{'Run 2 %':<12}{'Delta':<10}")
            print("-" * 64)
            for m in sorted(common_models):
                ws1 = compute_weighted_score(s1[m], prompts_data)
                ws2 = compute_weighted_score(s2[m], prompts_data)
                delta = ws2 - ws1
                sign = "+" if delta > 0 else ""
                print(f"{m:<30}{ws1:<12.1f}{ws2:<12.1f}{sign}{delta:<10.1f}")


def main():
    parser = argparse.ArgumentParser(description="Score Ollama benchmark results")
    parser.add_argument("--run-dir", type=str, help="Path to benchmark run directory")
    parser.add_argument("--format", choices=["table", "markdown", "json"], default="table")
    parser.add_argument("--compare", nargs="+", help="Compare multiple run directories")
    parser.add_argument("--save-markdown", action="store_true", help="Save markdown report to run dir")
    args = parser.parse_args()

    # Find project root
    script_dir = Path(__file__).parent
    project_dir = script_dir.parent

    if args.compare:
        run_dirs = [Path(d) for d in args.compare]
        compare_runs(run_dirs, project_dir)
        return

    if not args.run_dir:
        # Find the latest run
        results_dir = project_dir / "results"
        runs = sorted(results_dir.glob("run_*"))
        if not runs:
            print("No benchmark runs found. Run benchmark.sh first.")
            sys.exit(1)
        run_dir = runs[-1]
        print(f"Using latest run: {run_dir}")
    else:
        run_dir = Path(args.run_dir)

    if not run_dir.exists():
        print(f"Run directory not found: {run_dir}")
        sys.exit(1)

    prompts_data = load_prompts(project_dir)
    summaries = score_run(run_dir, project_dir)

    if not summaries:
        print("No results found in run directory.")
        sys.exit(1)

    # Save scored JSON
    save_scored_report(summaries, run_dir)

    # Display results
    if args.format == "table":
        print(format_table(summaries, prompts_data))
    elif args.format == "markdown":
        md = format_markdown(summaries, prompts_data, run_dir)
        print(md)
        if args.save_markdown:
            md_file = run_dir / "report.md"
            with open(md_file, "w") as f:
                f.write(md)
            print(f"\nMarkdown report saved to {md_file}")
    elif args.format == "json":
        with open(run_dir / "scored_results.json") as f:
            print(f.read())


if __name__ == "__main__":
    main()
