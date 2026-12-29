#!/bin/sh
# Optional shell environment for Inferrax-backed harnesses (source this file).
export INFERRAX_QWEN_BASE_URL="http://127.0.0.1:8082/v1"
export INFERRAX_GLIMMER_BASE_URL="http://127.0.0.1:8081/v1"
export INFERRAX_LAGUNA_BASE_URL="http://127.0.0.1:8083/v1"
export INFERRAX_API_KEY="inferrax"
# Generic OpenAI-compatible clients -> Inferrax Qwen 3.5
export OPENAI_BASE_URL="http://127.0.0.1:8082/v1"
export OPENAI_API_KEY="inferrax"
# Anthropic-compatible clients (claude, etc.) -> Inferrax Qwen 3.5
export ANTHROPIC_BASE_URL="http://127.0.0.1:8082"
export ANTHROPIC_AUTH_TOKEN="inferrax"
export ANTHROPIC_API_KEY=""
