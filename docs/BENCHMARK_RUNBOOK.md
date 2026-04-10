# Ollama Benchmark Runbook

> Run this quarterly (or when new models are released) to keep your local AI stack optimized.

## Quick Start

```bash
# 1. Run benchmarks against all models
./scripts/benchmark.sh

# 2. Score and generate report
python3 scripts/score.py --format markdown --save-markdown

# 3. View results
cat results/run_*/report.md   # latest run
```

## Prerequisites

- `ollama` running locally (`ollama serve`)
- `jq` installed (`brew install jq`)
- `python3` available (macOS default)
- No other heavy processes running (for consistent perf numbers)

## Benchmark Categories & Weights

| Category | Weight | Why | Prompts |
|----------|--------|-----|---------|
| Kubernetes | 20% | Daily K8s work: manifests, debugging, networking | 3 |
| DevOps | 20% | CI/CD, Terraform, Docker, bash scripting | 3 |
| AWS Solutions | 20% | Architecture, cost optimization, IAM, multi-region | 3 |
| Python | 15% | boto3, FastAPI, async patterns | 2 |
| Go | 15% | CLI tools, K8s controllers, concurrency | 2 |
| TypeScript | 10% | CDK, Express middleware, Zod | 2 |
| Embeddings | separate | Semantic similarity ranking (scored independently) | 2 |

## Workflow

### Monthly Check (5 minutes)

```bash
# Check for new model versions
./scripts/recommend_models.sh

# Pull any new recommended models
ollama pull qwen3:8b  # example
```

### Quarterly Full Benchmark (30-60 minutes)

```bash
# Step 1: Ensure all target models are pulled
ollama pull gemma3:1B
ollama pull fast-coder:latest
# ... pull any new models to test

# Step 2: Close heavy applications (consistent results)
# Step 3: Run full benchmark
./scripts/benchmark.sh

# Step 4: Score results
python3 scripts/score.py --format markdown --save-markdown

# Step 5: Compare with previous run (if exists)
python3 scripts/score.py --compare results/run_PREVIOUS results/run_LATEST

# Step 6: Update MODEL_INVENTORY.md with new recommendations
```

### Quick Test (5-10 minutes)

```bash
# Test specific models with 1 prompt per category
./scripts/benchmark.sh --quick --models "gemma3:1B,fast-coder:latest"
python3 scripts/score.py
```

### Test New Model

```bash
# Pull and benchmark a single new model
ollama pull qwen3:8b
./scripts/benchmark.sh --models "qwen3:8b"
python3 scripts/score.py --format table
```

## Scoring System

### Quality Score (0-10 per prompt)
Each prompt has evaluation criteria with point values. The scorer does **keyword/signal matching** against the response to check if key technical concepts are present.

**This is heuristic scoring** - it catches ~70-80% of quality signals automatically. For critical decisions, manually review the responses in `results/run_*/raw/`.

### Performance Metrics
- **tok/s**: Tokens per second (inference speed)
- **Latency**: Wall-clock time per prompt
- **Tokens generated**: Response length in tokens

### Weighted Score
The overall score weights category scores by their importance to your workflow:
```
weighted = sum(category_score_pct * category_weight) / sum(weights)
```

## Interpreting Results

### Score Ranges

| Range | Meaning |
|-------|---------|
| 80-100% | Excellent - model deeply understands the domain |
| 60-80% | Good - handles most tasks, misses some nuance |
| 40-60% | Adequate - basic competence, needs review |
| 20-40% | Poor - significant gaps, not recommended |
| 0-20% | Unsuitable - wrong model for this task |

### What to Look For

1. **Quality vs Speed tradeoff**: Cloud models will score higher but local models are faster. Find your acceptable quality threshold.
2. **Category specialists**: Some models excel at K8s but fail at AWS design. Use the category breakdown.
3. **Regression detection**: Compare runs to catch model quality changes after updates.
4. **Cost efficiency**: Cloud models have per-token costs. Factor this into heavy-use scenarios.

## File Structure

```
ollama/
├── benchmarks/
│   └── prompts.json          # Test prompts with eval criteria
├── docs/
│   ├── MODEL_INVENTORY.md    # Current model inventory & mapping
│   └── BENCHMARK_RUNBOOK.md  # This file
├── results/
│   └── run_YYYYMMDD_HHMMSS/  # Each benchmark run
│       ├── metadata.json     # System info, models tested
│       ├── raw/              # Raw model responses
│       ├── scored_results.json
│       ├── report.md         # Human-readable report
│       └── embedding_*.json  # Embedding benchmark results
└── scripts/
    ├── benchmark.sh          # Main benchmark runner
    ├── score.py              # Scoring and reporting
    └── recommend_models.sh   # Model discovery & gap analysis
```

## Adding New Test Prompts

Edit `benchmarks/prompts.json` and add to the appropriate category:

```json
{
  "id": "k8s-04",
  "name": "Short descriptive name",
  "prompt": "The full prompt text...",
  "eval": {
    "max_score": 10,
    "criteria": [
      {"signal": "keyword or concept to check for in response", "points": 2},
      {"signal": "another signal", "points": 3}
    ]
  }
}
```

**Guidelines for good prompts:**
- Be specific and realistic (based on actual work scenarios)
- Include enough constraints to test deep understanding
- Evaluation signals should be concrete technical terms, not vague concepts
- Points should sum to max_score (typically 10)

## Adjusting Weights

Edit the `weight` field in each category in `benchmarks/prompts.json`. Weights should sum to 1.0 (excluding embeddings).

```json
"kubernetes": {
  "weight": 0.25,  // Increase if K8s becomes more of your focus
  ...
}
```

## Troubleshooting

| Issue | Fix |
|-------|-----|
| Model timeout | Increase `--timeout` (default 120s). Cloud models may be slow. |
| No models found | Ensure `ollama serve` is running. Check `ollama list`. |
| Low scores on good models | Review raw responses - the heuristic scorer may miss valid answers. Update signal keywords. |
| Out of memory | Close other apps. Use `--models` to test one at a time. |
| Cloud model errors | Check Ollama cloud connectivity. Models ending in `-cloud` need internet. |
