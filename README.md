# Ollama Benchmark Suite

> Optimized for your workflow: DevOps, Kubernetes, Python/Go/TS coding, AWS solutions engineering

## What's Included

```
ollama/
├── benchmarks/
│   └── prompts.json          # 17 expert-crafted prompts with eval criteria
├── docs/
│   ├── MODEL_INVENTORY.md    # Your current model setup & optimization tips
│   └── BENCHMARK_RUNBOOK.md  # How to run benchmarks quarterly
├── results/                  # Benchmark outputs (created on first run)
└── scripts/
    ├── benchmark.sh          # Main benchmark runner
    ├── score.py              # Scoring engine & reports
    └── recommend_models.sh   # Gap analysis & new model discovery
```

## Quick Start

```bash
# See what models you should install for your workload
./scripts/recommend_models.sh

# Install a recommended model
ollama pull qwen3:8b

# Run a quick test to validate everything works
./scripts/benchmark.sh --quick --models "gemma3:1B,qwen3:8b" --timeout 30

# Score the results
python3 scripts/score.py --format table

# Run full benchmark quarterly
./scripts/benchmark.sh
python3 scripts/score.py --format markdown --save-markdown
```

## Your Current Setup Analysis

Based on your installed models and hardware (M3 Pro 18GB), here's what we found:

### Strengths
- ✅ **Cloud models ready**: You have access to the best coding models available (`qwen3-coder:480b-cloud`, `qwen3-coder-next:cloud`)
- ✅ **Embedding models**: Good foundation for RAG/search workflows
- ✅ **Fast local fallback**: `gemma3:1B` and `fast-coder:latest` for offline work

### Gaps to Address
1. **No strong local coding model**: Your local models (1B, 2B) are too small for complex code generation
2. **No reasoning-focused model**: For architecture decisions, a model like `phi4:14b` would help
3. **Embedding context mismatch**: `mxbai-embed-large` has only 512 context tokens

### Recommended Next Steps

1. **Install a primary local coding model**:
   ```bash
   ollama pull qwen3:8b  # 8B params, ~5GB, strong coding
   ```

2. **Run a full benchmark** (takes 30-60 mins):
   ```bash
   ./scripts/benchmark.sh  # Tests all non-embedding models
   python3 scripts/score.py --format markdown --save-markdown
   ```

3. **Review results in `results/run_*/report.md`** to see which model performs best for your specific use cases

## How It Works

### Benchmark Prompts
We crafted 17 expert-level prompts that mirror your daily work:

| Category | Prompts | Examples |
|----------|---------|----------|
| Kubernetes | 3 | Debug CrashLoopBackOff, HPA with custom metrics, NetworkPolicy |
| DevOps | 3 | GitHub Actions with caching, Terraform state migration, Log analyzer |
| AWS Solutions | 3 | Multi-region active-active design, EKS cost optimization, IAM policies |
| Python | 2 | Async S3 processor, FastAPI with testing |
| Go | 2 | Concurrent health checker, K8s controller |
| TypeScript | 2 | CDK construct, Zod validation middleware |

Each prompt includes **automated evaluation criteria** - the scorer checks if key technical concepts appear in responses.

### Scoring System
- **Quality Score**: 0-100% per prompt based on technical signal matching
- **Performance**: Tokens/sec and wall-clock latency
- **Weighted Overall**: Categories weighted by importance to your workflow

### Quarterly Workflow
1. Run `./scripts/recommend_models.sh` to discover new models
2. Pull any interesting new models
3. Run `./scripts/benchmark.sh` 
4. Score with `python3 scripts/score.py --format markdown --save-markdown`
5. Compare with previous runs: `python3 scripts/score.py --compare run_A run_B`

## Files You Should Know

| File | Purpose |
|------|---------|
| `benchmarks/prompts.json` | All test prompts with evaluation criteria |
| `docs/MODEL_INVENTORY.md` | Your current setup, gaps, and optimization tips |
| `docs/BENCHMARK_RUNBOOK.md` | Detailed instructions for recurring runs |
| `scripts/benchmark.sh` | Main test runner |
| `scripts/score.py` | Automated scoring and reporting |
| `scripts/recommend_models.sh` | Gap analysis and new model discovery |

## Need Help?

- **Add new test prompts**: Edit `benchmarks/prompts.json`
- **Adjust category weights**: Change `weight` values in prompts.json
- **Troubleshoot**: Check `docs/BENCHMARK_RUNBOOK.md`
- **Customize for your team**: Fork and adapt to your specific workflows
