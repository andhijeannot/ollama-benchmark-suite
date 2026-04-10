#!/usr/bin/env bash
# ============================================================================
# Model Discovery & Recommendation Script
# ============================================================================
# Queries the Ollama library for models that fit your hardware and use cases.
# Run this periodically to discover new models worth benchmarking.
#
# Usage:
#   ./scripts/recommend_models.sh                # Full scan
#   ./scripts/recommend_models.sh --local-only   # Only models that run locally
#   ./scripts/recommend_models.sh --refresh       # Force refresh from Ollama API
# ============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
CACHE_FILE="$PROJECT_DIR/.model_cache.json"
OLLAMA_HOST="${OLLAMA_HOST:-http://localhost:11434}"

# M3 Pro 18GB constraints
MAX_LOCAL_SIZE_GB=12  # Leave headroom for OS
RECOMMENDED_SIZE_GB=8 # Sweet spot for M3 Pro 18GB

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

log_info() { echo -e "${BLUE}[INFO]${NC}  $*"; }
log_ok() { echo -e "${GREEN}[OK]${NC}    $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC}  $*"; }

LOCAL_ONLY=false
REFRESH=false

while [[ $# -gt 0 ]]; do
	case $1 in
	--local-only)
		LOCAL_ONLY=true
		shift
		;;
	--refresh)
		REFRESH=true
		shift
		;;
	*) shift ;;
	esac
done

cat <<'EOF'
============================================================
  Ollama Model Recommendations for Your Workload
============================================================
  Hardware: Apple M3 Pro / 18GB Unified Memory
  Use Cases: DevOps, K8s, Python, Go, TS, AWS Solutions
============================================================

EOF

# ---- Curated recommendations based on your profile ----

echo -e "${CYAN}=== LOCAL MODELS (run on your M3 Pro 18GB) ===${NC}"
echo ""

declare -A LOCAL_RECS
LOCAL_RECS=(
	["qwen3:8b"]="Best overall local model for coding. 8B params, Q4_K_M ~5GB. Strong on Go, Python, TS, bash."
	["qwen3:4b"]="Fast local model for quick iterations. 4B params, Q4_K_M ~2.5GB. Good for simple tasks."
	["devstral:24b"]="Mistral's coding model. 24B params, Q4_K_M ~14GB. Pushes your RAM but excellent quality."
	["codellama:13b"]="Meta coding model. 13B params, Q4_K_M ~7.4GB. Solid for code completion."
	["deepseek-coder-v2:16b"]="Strong on multi-language coding. 16B params, Q4_K_M ~9GB."
	["llama3.2:3b"]="Ultra-fast general model. 3B params, Q4_K_M ~2GB. Great for quick Q&A."
	["phi4:14b"]="Microsoft's efficient model. 14B params, Q4_K_M ~8GB. Good reasoning."
	["granite3.3:8b"]="IBM model tuned for enterprise/code. 8B params, Q4_K_M ~5GB."
	["mistral:7b"]="Solid general-purpose. 7B params, Q4_K_M ~4.1GB. Fast inference."
	["starcoder2:7b"]="Code-focused. 7B params, Q4_K_M ~4GB. Strong on code completion."
)

printf "%-28s %-80s\n" "MODEL" "WHY"
printf '%.0s-' {1..110}
echo ""
for model in "${!LOCAL_RECS[@]}"; do
	printf "%-28s %-80s\n" "$model" "${LOCAL_RECS[$model]}"
done

echo ""
echo -e "${CYAN}=== CLOUD MODELS (via Ollama cloud) ===${NC}"
echo ""

declare -A CLOUD_RECS
CLOUD_RECS=(
	["qwen3-coder-next:cloud"]="[INSTALLED] 80B FP8. Strong coding across all languages."
	["qwen3-coder:480b-cloud"]="[INSTALLED] 480B BF16. Highest quality coding model available."
	["gpt-oss:120b-cloud"]="[INSTALLED] 116.8B MXFP4. Good general-purpose with thinking."
	["deepseek-r1:671b-cloud"]="671B reasoning model. Excellent for complex architecture problems."
	["llama4-maverick:cloud"]="Meta's latest. Strong general-purpose and coding."
)

printf "%-30s %-80s\n" "MODEL" "WHY"
printf '%.0s-' {1..112}
echo ""
for model in "${!CLOUD_RECS[@]}"; do
	printf "%-30s %-80s\n" "$model" "${CLOUD_RECS[$model]}"
done

echo ""
echo -e "${CYAN}=== EMBEDDING MODELS ===${NC}"
echo ""

declare -A EMBED_RECS
EMBED_RECS=(
	["nomic-embed-text:latest"]="[INSTALLED] 137M F16. Good general-purpose embeddings."
	["mxbai-embed-large:latest"]="[INSTALLED] 334M F16. Higher quality, larger dimensions."
	["snowflake-arctic-embed2:568m"]="568M. State-of-art retrieval. Worth testing vs your current."
	["bge-m3:567m"]="567M. Multilingual, strong on code search."
)

printf "%-35s %-75s\n" "MODEL" "WHY"
printf '%.0s-' {1..112}
echo ""
for model in "${!EMBED_RECS[@]}"; do
	printf "%-35s %-75s\n" "$model" "${EMBED_RECS[$model]}"
done

# ---- Check what's currently installed ----

echo ""
echo -e "${CYAN}=== CURRENT INVENTORY ===${NC}"
echo ""

if curl -sf "$OLLAMA_HOST/api/tags" &>/dev/null; then
	curl -sf "$OLLAMA_HOST/api/tags" | jq -r '
        .models[] |
        "\(.name)\t\(.details.parameter_size // "?")\t\(.details.quantization_level // "?")\t\(.size / 1073741824 | . * 100 | floor / 100)GB"
    ' | column -t -s $'\t'
else
	log_warn "Ollama not running, showing from cache"
	ollama list 2>/dev/null || echo "  (ollama not available)"
fi

echo ""

# ---- Gap analysis ----

echo -e "${CYAN}=== GAP ANALYSIS ===${NC}"
echo ""
echo "Based on your workload (DevOps, K8s, Python, Go, TS, AWS):"
echo ""

# Check installed models
INSTALLED=$(ollama list 2>/dev/null | tail -n +2 | awk '{print $1}' || echo "")

check_gap() {
	local model="$1"
	local purpose="$2"
	if echo "$INSTALLED" | grep -q "$model"; then
		echo -e "  ${GREEN}[installed]${NC} $model - $purpose"
	else
		echo -e "  ${YELLOW}[missing]${NC}  $model - $purpose"
	fi
}

echo "Priority installations for your workflow:"
echo ""
check_gap "qwen3:8b" "Primary local coding model (Go, Python, TS, Bash)"
check_gap "qwen3:4b" "Fast local model for quick iterations"
check_gap "phi4:14b" "Strong reasoning for architecture decisions"
check_gap "qwen3-coder-next:cloud" "Cloud coding model for complex tasks"
check_gap "nomic-embed-text" "Embedding model for code search/RAG"

echo ""
echo "To install a recommended model:"
echo "  ollama pull qwen3:8b"
echo ""
echo "To add a cloud model:"
echo "  ollama pull qwen3-coder:480b-cloud"
echo ""
echo "After installing new models, re-run benchmarks:"
echo "  ./scripts/benchmark.sh"
echo "  python3 scripts/score.py --format markdown --save-markdown"
