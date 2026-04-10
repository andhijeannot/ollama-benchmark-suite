#!/usr/bin/env bash
# ============================================================================
# Ollama Model Benchmark Runner
# ============================================================================
# Runs structured prompts against all configured models and records results.
# Designed for periodic re-runs (monthly/quarterly) to track model changes.
#
# Usage:
#   ./scripts/benchmark.sh                    # Run all benchmarks
#   ./scripts/benchmark.sh --models "gemma3:1B,fast-coder:latest"
#   ./scripts/benchmark.sh --categories "kubernetes,golang"
#   ./scripts/benchmark.sh --quick            # 1 prompt per category
#   ./scripts/benchmark.sh --dry-run          # Show what would run
#
# Requirements: ollama, jq, curl
# ============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
PROMPTS_FILE="$PROJECT_DIR/benchmarks/prompts.json"
RESULTS_DIR="$PROJECT_DIR/results"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
RUN_DIR="$RESULTS_DIR/run_$TIMESTAMP"

# Defaults
OLLAMA_HOST="${OLLAMA_HOST:-http://localhost:11434}"
MODELS=""
CATEGORIES=""
QUICK_MODE=false
DRY_RUN=false
TIMEOUT=300  # seconds per prompt (qwen3/thinking models need extra time)
NUM_CTX=4096 # context window for benchmarks

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

usage() {
	cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Options:
  --models MODELS       Comma-separated list of models to test (default: all non-embedding)
  --categories CATS     Comma-separated categories to test (default: all)
  --quick               Run only 1 prompt per category
  --dry-run             Show what would be tested without running
  --timeout SECS        Timeout per prompt in seconds (default: 120)
  --num-ctx SIZE        Context window size (default: 4096)
  --host URL            Ollama API URL (default: http://localhost:11434)
  -h, --help            Show this help
EOF
	exit 0
}

# Parse arguments
while [[ $# -gt 0 ]]; do
	case $1 in
	--models)
		MODELS="$2"
		shift 2
		;;
	--categories)
		CATEGORIES="$2"
		shift 2
		;;
	--quick)
		QUICK_MODE=true
		shift
		;;
	--dry-run)
		DRY_RUN=true
		shift
		;;
	--timeout)
		TIMEOUT="$2"
		shift 2
		;;
	--num-ctx)
		NUM_CTX="$2"
		shift 2
		;;
	--host)
		OLLAMA_HOST="$2"
		shift 2
		;;
	-h | --help) usage ;;
	*)
		echo "Unknown option: $1"
		usage
		;;
	esac
done

# ---- Helpers ----

log_info() { echo -e "${BLUE}[INFO]${NC}  $*" >&2; }
log_ok() { echo -e "${GREEN}[OK]${NC}    $*" >&2; }
log_warn() { echo -e "${YELLOW}[WARN]${NC}  $*" >&2; }
log_err() { echo -e "${RED}[ERROR]${NC} $*" >&2; }
log_bench() { echo -e "${CYAN}[BENCH]${NC} $*" >&2; }

check_deps() {
	local missing=()
	for cmd in ollama jq curl; do
		if ! command -v "$cmd" &>/dev/null; then
			missing+=("$cmd")
		fi
	done
	if [[ ${#missing[@]} -gt 0 ]]; then
		log_err "Missing dependencies: ${missing[*]}"
		exit 1
	fi
}

check_ollama() {
	if ! curl -sf "$OLLAMA_HOST/api/tags" &>/dev/null; then
		log_err "Ollama not reachable at $OLLAMA_HOST. Is it running?"
		exit 1
	fi
	log_ok "Ollama is running at $OLLAMA_HOST"
}

get_models() {
	if [[ -n "$MODELS" ]]; then
		echo "$MODELS" | tr ',' '\n'
	else
		# Get all models from Ollama API
		curl -sf "$OLLAMA_HOST/api/tags" | jq -r '.models[].name'
	fi
}

get_categories() {
	if [[ -n "$CATEGORIES" ]]; then
		echo "$CATEGORIES" | tr ',' '\n'
	else
		jq -r '.categories | keys[]' "$PROMPTS_FILE" | grep -v "embedding_quality"
	fi
}

# ---- Core benchmark function ----

run_prompt() {
	local model="$1"
	local prompt_id="$2"
	local prompt_text="$3"
	local category="$4"
	local output_file="$5"

	local start_ns end_ns elapsed_ms
	local response_file="$RUN_DIR/raw/${model//[:\/]/_}_${prompt_id}.json"

	log_bench "  [$prompt_id] Sending to $model..."

	start_ns=$(python3 -c "import time; print(int(time.time_ns()))")

	# Call Ollama API
	local api_response
	api_response=$(curl -sf --max-time "$TIMEOUT" "$OLLAMA_HOST/api/generate" \
		-d "$(
			jq -n \
				--arg model "$model" \
				--arg prompt "$prompt_text" \
				--argjson num_ctx "$NUM_CTX" \
				'{
                model: $model,
                prompt: $prompt,
                stream: false,
                options: {
                    num_ctx: $num_ctx,
                    temperature: 0.1
                }
            }'
		)" 2>&1) || true

	end_ns=$(python3 -c "import time; print(int(time.time_ns()))")
	elapsed_ms=$(((end_ns - start_ns) / 1000000))

	if [[ -z "$api_response" ]] || ! echo "$api_response" | jq -e '.response' &>/dev/null; then
		log_warn "  [$prompt_id] Failed or timed out on $model"
		jq -n \
			--arg model "$model" \
			--arg prompt_id "$prompt_id" \
			--arg category "$category" \
			--argjson elapsed_ms "$elapsed_ms" \
			--arg error "${api_response:-timeout}" \
			'{
                model: $model,
                prompt_id: $prompt_id,
                category: $category,
                status: "error",
                error: $error,
                elapsed_ms: $elapsed_ms,
                response: "",
                tokens_generated: 0,
                tokens_per_second: 0
            }' >"$response_file"
	else
		local response_text tokens_generated eval_duration total_duration tok_per_sec
		response_text=$(echo "$api_response" | jq -r '.response // ""')
		tokens_generated=$(echo "$api_response" | jq -r '.eval_count // 0')
		eval_duration=$(echo "$api_response" | jq -r '.eval_duration // 0')
		total_duration=$(echo "$api_response" | jq -r '.total_duration // 0')

		if [[ "$eval_duration" -gt 0 ]]; then
			tok_per_sec=$(python3 -c "print(round($tokens_generated / ($eval_duration / 1e9), 2))")
		else
			tok_per_sec=0
		fi

		local response_length=${#response_text}

		jq -n \
			--arg model "$model" \
			--arg prompt_id "$prompt_id" \
			--arg category "$category" \
			--argjson elapsed_ms "$elapsed_ms" \
			--arg response "$response_text" \
			--argjson tokens_generated "$tokens_generated" \
			--argjson tok_per_sec "$tok_per_sec" \
			--argjson response_length "$response_length" \
			--argjson total_duration "$total_duration" \
			--argjson eval_duration "$eval_duration" \
			'{
                model: $model,
                prompt_id: $prompt_id,
                category: $category,
                status: "ok",
                elapsed_ms: $elapsed_ms,
                response: $response,
                response_length: $response_length,
                tokens_generated: $tokens_generated,
                tokens_per_second: $tok_per_sec,
                total_duration_ns: $total_duration,
                eval_duration_ns: $eval_duration
            }' >"$response_file"

		log_ok "  [$prompt_id] Done: ${tokens_generated} tokens, ${tok_per_sec} tok/s, ${elapsed_ms}ms"
	fi

	echo "$response_file"
}

# ---- Embedding benchmark ----

run_embedding_benchmark() {
	local model="$1"
	local output_file="$RUN_DIR/embedding_${model//[:\/]/_}.json"

	log_bench "Running embedding benchmarks on $model..."

	local embed_prompts
	embed_prompts=$(jq -c '.categories.embedding_quality.prompts[]' "$PROMPTS_FILE")

	local results="[]"

	while IFS= read -r prompt_obj; do
		local prompt_id anchor candidates
		prompt_id=$(echo "$prompt_obj" | jq -r '.id')
		anchor=$(echo "$prompt_obj" | jq -r '.anchor')

		log_bench "  [$prompt_id] Embedding anchor: ${anchor:0:50}..."

		# Get anchor embedding
		local anchor_embed
		anchor_embed=$(curl -sf "$OLLAMA_HOST/api/embed" \
			-d "$(jq -n --arg model "$model" --arg input "$anchor" \
				'{model: $model, input: $input}')" |
			jq -r '.embeddings[0]') || {
			log_warn "  Failed to embed anchor"
			continue
		}

		# Get candidate embeddings and compute cosine similarity
		local candidate_results="[]"
		local idx=0
		while IFS= read -r candidate; do
			local ctext expected_rank
			ctext=$(echo "$candidate" | jq -r '.text')
			expected_rank=$(echo "$candidate" | jq -r '.expected_rank')

			local cand_embed
			cand_embed=$(curl -sf "$OLLAMA_HOST/api/embed" \
				-d "$(jq -n --arg model "$model" --arg input "$ctext" \
					'{model: $model, input: $input}')" |
				jq -r '.embeddings[0]') || {
				log_warn "  Failed to embed candidate $idx"
				continue
			}

			# Compute cosine similarity in Python
			local similarity
			similarity=$(python3 -c "
import json, math
a = json.loads('$anchor_embed')
b = json.loads('$cand_embed')
dot = sum(x*y for x,y in zip(a,b))
na = math.sqrt(sum(x*x for x in a))
nb = math.sqrt(sum(x*x for x in b))
print(round(dot/(na*nb), 6))
" 2>/dev/null) || similarity="0"

			candidate_results=$(echo "$candidate_results" | jq \
				--arg text "$ctext" \
				--argjson expected_rank "$expected_rank" \
				--argjson similarity "$similarity" \
				'. + [{text: $text, expected_rank: $expected_rank, similarity: $similarity}]')

			idx=$((idx + 1))
		done < <(echo "$prompt_obj" | jq -c '.candidates[]')

		# Sort by similarity descending and compute ranking correlation
		local sorted_results
		sorted_results=$(echo "$candidate_results" | jq 'sort_by(-.similarity) | to_entries | map(.value + {actual_rank: (.key + 1)})')

		# Compute Spearman rank correlation
		local spearman
		spearman=$(python3 -c "
import json
data = json.loads('$(echo "$sorted_results" | jq -c .)')
n = len(data)
d_sq_sum = sum((item['expected_rank'] - item['actual_rank'])**2 for item in data)
rho = 1 - (6 * d_sq_sum) / (n * (n**2 - 1))
print(round(rho, 4))
" 2>/dev/null) || spearman="0"

		results=$(echo "$results" | jq \
			--arg prompt_id "$prompt_id" \
			--argjson spearman "$spearman" \
			--argjson rankings "$sorted_results" \
			'. + [{prompt_id: $prompt_id, spearman_correlation: $spearman, rankings: $rankings}]')

		log_ok "  [$prompt_id] Spearman correlation: $spearman"
	done <<<"$embed_prompts"

	echo "$results" | jq --arg model "$model" '{model: $model, results: .}' >"$output_file"
	log_ok "Embedding results saved to $output_file"
}

# ---- Main ----

main() {
	check_deps
	check_ollama

	log_info "=== Ollama Benchmark Suite ==="
	log_info "Timestamp: $TIMESTAMP"
	log_info "Host: $OLLAMA_HOST"

	# Collect system info
	local system_info
	system_info=$(jq -n \
		--arg cpu "$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo unknown)" \
		--arg ram "$(sysctl -n hw.memsize 2>/dev/null | awk '{printf "%.0f GB", $0/1073741824}' || echo unknown)" \
		--arg os "$(sw_vers -productVersion 2>/dev/null || uname -r)" \
		--arg ollama_version "$(ollama --version 2>/dev/null || echo unknown)" \
		--arg timestamp "$TIMESTAMP" \
		'{cpu: $cpu, ram: $ram, os: $os, ollama_version: $ollama_version, timestamp: $timestamp}')

	# Get models and categories ( macOS compatible )
	local models_list categories_list
	readarray -t models_list < <(get_models) 2>/dev/null || IFS=$'\n' models_list=($(get_models))
	readarray -t categories_list < <(get_categories) 2>/dev/null || IFS=$'\n' categories_list=($(get_categories))

	if [[ ${#models_list[@]} -eq 0 ]]; then
		log_err "No models found to benchmark"
		exit 1
	fi

	log_info "Models: ${models_list[*]}"
	log_info "Categories: ${categories_list[*]}"

	# Separate embedding models
	local gen_models=() embed_models=()
	for m in "${models_list[@]}"; do
		# Check if model name contains embedding indicators
		if [[ "$m" == *"embed"* ]] || [[ "$m" == *"embedding"* ]]; then
			embed_models+=("$m")
		else
			gen_models+=("$m")
		fi
	done

	if [[ "$DRY_RUN" == "true" ]]; then
		log_info "=== DRY RUN ==="
		log_info "Generation models: ${gen_models[*]}"
		log_info "Embedding models: ${embed_models[*]}"
		for cat in "${categories_list[@]}"; do
			local prompts
			prompts=$(jq -r ".categories.${cat}.prompts[].id" "$PROMPTS_FILE" 2>/dev/null)
			log_info "  $cat: $(echo "$prompts" | wc -l | tr -d ' ') prompts"
			echo "$prompts" | while read -r pid; do
				log_info "    - $pid"
			done
		done
		exit 0
	fi

	# Create output directories
	mkdir -p "$RUN_DIR/raw"

	# Save run metadata
	echo "$system_info" | jq \
		--argjson gen_models "$(printf '%s\n' "${gen_models[@]}" | jq -R . | jq -s .)" \
		--argjson embed_models "$(printf '%s\n' "${embed_models[@]}" | jq -R . | jq -s .)" \
		--argjson categories "$(printf '%s\n' "${categories_list[@]}" | jq -R . | jq -s .)" \
		--argjson quick "$QUICK_MODE" \
		--argjson timeout "$TIMEOUT" \
		--argjson num_ctx "$NUM_CTX" \
		'. + {gen_models: $gen_models, embed_models: $embed_models, categories: $categories, quick_mode: $quick, timeout_seconds: $timeout, num_ctx: $num_ctx}' \
		>"$RUN_DIR/metadata.json"

	# ---- Run generation benchmarks ----
	local total_prompts=0 completed=0 failed=0

	for model in "${gen_models[@]}"; do
		log_info ""
		log_info "========================================="
		log_info "Model: $model"
		log_info "========================================="

		# Pre-load the model
		log_info "Warming up $model..."
		curl -sf "$OLLAMA_HOST/api/generate" \
			-d "{\"model\": \"$model\", \"prompt\": \"Hello\", \"stream\": false}" &>/dev/null || true

		for cat in "${categories_list[@]}"; do
			log_info "--- Category: $cat ---"

			local prompts
			if [[ "$QUICK_MODE" == "true" ]]; then
				prompts=$(jq -c ".categories.${cat}.prompts[0:1][]" "$PROMPTS_FILE" 2>/dev/null)
			else
				prompts=$(jq -c ".categories.${cat}.prompts[]" "$PROMPTS_FILE" 2>/dev/null)
			fi

			if [[ -z "$prompts" ]]; then
				log_warn "No prompts found for category: $cat"
				continue
			fi

			while IFS= read -r prompt_obj; do
				local pid ptext
				pid=$(echo "$prompt_obj" | jq -r '.id')
				ptext=$(echo "$prompt_obj" | jq -r '.prompt')
				total_prompts=$((total_prompts + 1))

				result_file=$(run_prompt "$model" "$pid" "$ptext" "$cat" "$RUN_DIR") || true

				if [[ -f "$result_file" ]] && jq -e '.status == "ok"' "$result_file" &>/dev/null; then
					completed=$((completed + 1))
				else
					failed=$((failed + 1))
				fi
			done <<<"$prompts"
		done
	done

	# ---- Run embedding benchmarks ----
	for model in "${embed_models[@]}"; do
		log_info ""
		log_info "========================================="
		log_info "Embedding Model: $model"
		log_info "========================================="
		run_embedding_benchmark "$model"
	done

	# ---- Score and generate report automatically ----
	log_info ""
	log_info "Generating report..."
	python3 "$PROJECT_DIR/scripts/score.py" \
		--run-dir "$RUN_DIR" \
		--format markdown \
		--save-markdown 2>&1 | grep -v "^#" | grep -v "^\*\*" | head -5 || true

	# ---- Summary ----
	log_info ""
	log_info "========================================="
	log_info "Benchmark Complete"
	log_info "========================================="
	log_info "Total prompts: $total_prompts"
	log_ok "Completed: $completed"
	[[ $failed -gt 0 ]] && log_warn "Failed/timed out: $failed"
	log_info ""
	log_ok "Report: $RUN_DIR/report.md"
	log_ok "Scores: $RUN_DIR/scored_results.json"
	log_info ""
	log_info "To view table summary:"
	log_info "  python3 scripts/score.py --run-dir $RUN_DIR --format table"
}

main "$@"
