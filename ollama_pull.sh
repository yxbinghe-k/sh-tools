#!/bin/bash
set -euo pipefail

# ==================== 可配置参数 ====================
# 要拉取的模型名称
#MODEL_NAME="deepseek-coder-v2:16b"
#MODEL_NAME="ministral-3:8b"
MODEL_NAME="qwen2.5:14b"
# 单次拉取尝试的超时时间（秒），可根据网络情况调整
PULL_TIMEOUT=120
# 两次尝试之间的间隔时间（秒）
RETRY_INTERVAL=3
# 最大重试次数（0表示无限重试）
MAX_RETRIES=0
# ===================================================

# 初始化重试计数器
retry_count=0

# 检查ollama是否已安装并可用
check_ollama() {
    if ! command -v ollama &> /dev/null; then
        echo "错误: 未找到ollama命令，请先安装Ollama并确保其在PATH中"
        exit 1
    fi

    # 检查ollama服务是否运行
    if ! ollama list &> /dev/null; then
        echo "错误: Ollama服务未运行，请先执行 'ollama serve' 启动服务"
        exit 1
    fi
}

# 检查模型是否已存在
check_model_exists() {
    if ollama list | grep -q "^$MODEL_NAME\s"; then
        return 0  # 模型存在
    else
        return 1  # 模型不存在
    fi
}

# 主拉取逻辑
main() {
    echo "开始拉取模型: $MODEL_NAME"
    echo "单次拉取超时: ${PULL_TIMEOUT}秒 | 重试间隔: ${RETRY_INTERVAL}秒 | 最大重试次数: ${MAX_RETRIES:-无限}"
    echo "================================================"

    # 先检查模型是否已存在
    if check_model_exists; then
        echo "✅ 模型 $MODEL_NAME 已存在，无需拉取"
        exit 0
    fi

    # 循环拉取
    while true; do
        # 检查最大重试次数
        if [ $MAX_RETRIES -gt 0 ] && [ $retry_count -ge $MAX_RETRIES ]; then
            echo "❌ 达到最大重试次数($MAX_RETRIES)，停止拉取"
            exit 1
        fi

        retry_count=$((retry_count + 1))
        echo "🔄 第 $retry_count 次尝试拉取模型 $MODEL_NAME (超时: ${PULL_TIMEOUT}秒)"

        # 启动ollama run（后台运行）
        ollama run "$MODEL_NAME" &
        PID=$!

        # 等待指定时间或进程结束
        timeout $PULL_TIMEOUT tail --pid=$PID -f /dev/null

        # 检查进程是否还在运行，若在则终止
        if ps -p $PID > /dev/null; then
            echo "⏳ 超时，终止当前拉取进程 (PID: $PID)"
            kill $PID 2>/dev/null || true
            wait $PID 2>/dev/null || true
        fi

        # 检查模型是否已下载完成
        if check_model_exists; then
            echo "✅ 模型 $MODEL_NAME 拉取完成！"
            exit 0
        fi

        # 等待后重试
        echo "⌛ 等待 ${RETRY_INTERVAL} 秒后重试..."
        sleep $RETRY_INTERVAL
    done
}

# 执行前置检查并启动主逻辑
check_ollama
main
