#!/bin/bash
# ============================================================
# mysql-backup-restore.sh
# MySQL / MariaDB 数据库 备份 & 恢复 交互式工具
# ============================================================

set -e

# ---------- 基础函数 ----------
pause() {
    read -rp "按 Enter 键继续..."
}

abort() {
    echo "❌ 操作已取消"
    exit 1
}

# ---------- 环境检测 ----------
command -v mysql >/dev/null 2>&1 || { echo "❌ 未找到 mysql 客户端"; exit 1; }
command -v mysqldump >/dev/null 2>&1 || { echo "❌ 未找到 mysqldump"; exit 1; }

# ---------- 连接信息 ----------
read -rp "MySQL 主机 [127.0.0.1]: " DB_HOST
DB_HOST=${DB_HOST:-127.0.0.1}

read -rp "MySQL 端口 [3306]: " DB_PORT
DB_PORT=${DB_PORT:-3306}

read -rp "MySQL 用户 [root]: " DB_USER
DB_USER=${DB_USER:-root}

read -srp "MySQL 密码: " DB_PASS
echo

MYSQL_BASE_CMD=(mysql -h"$DB_HOST" -P"$DB_PORT" -u"$DB_USER")
DUMP_BASE_CMD=(mysqldump -h"$DB_HOST" -P"$DB_PORT" -u"$DB_USER")

# ---------- 主菜单 ----------
clear
echo "=================================================="
echo " MySQL 数据库备份 / 恢复 工具"
echo "=================================================="
echo "1) 数据库备份"
echo "2) 数据库恢复"
echo "q) 退出"
echo "--------------------------------------------------"

read -rp "请选择操作: " ACTION

case "$ACTION" in
# ============================================================
# 备份
# ============================================================
1)
    echo
    echo "📦 备份模式选择"
    echo "1) 全部数据库"
    echo "2) 指定数据库"
    read -rp "请选择: " BK_TYPE

    BACKUP_DIR="./mysql_backup"
    mkdir -p "$BACKUP_DIR"
    TIMESTAMP=$(date +"%Y%m%d_%H%M%S")

    COMMON_OPTS=(
        --single-transaction
        --routines
        --triggers
        --events
        --set-gtid-purged=OFF
    )

    read -rp "是否仅备份结构（不含数据）？[y/N]: " STRUCT_ONLY
    if [[ "$STRUCT_ONLY" =~ ^[Yy]$ ]]; then
        COMMON_OPTS+=(-d)
    fi

    if [[ "$BK_TYPE" == "1" ]]; then
        OUT_FILE="$BACKUP_DIR/all_databases_$TIMESTAMP.sql"
        echo "▶ 开始全库备份..."
        MYSQL_PWD="$DB_PASS" \
        "${DUMP_BASE_CMD[@]}" "${COMMON_OPTS[@]}" --all-databases > "$OUT_FILE"

    elif [[ "$BK_TYPE" == "2" ]]; then
        echo "可用数据库列表："
        MYSQL_PWD="$DB_PASS" \
        "${MYSQL_BASE_CMD[@]}" -e "SHOW DATABASES;" | grep -Ev "Database|information_schema|performance_schema|sys"

        read -rp "请输入数据库名: " DB_NAME
        [[ -z "$DB_NAME" ]] && abort

        OUT_FILE="$BACKUP_DIR/${DB_NAME}_$TIMESTAMP.sql"
        echo "▶ 开始备份数据库 [$DB_NAME]..."
        MYSQL_PWD="$DB_PASS" \
        "${DUMP_BASE_CMD[@]}" "${COMMON_OPTS[@]}" "$DB_NAME" > "$OUT_FILE"
    else
        abort
    fi

    if [[ -s "$OUT_FILE" ]]; then
        echo "✅ 备份完成：$OUT_FILE"
        ls -lh "$OUT_FILE"
    else
        echo "❌ 备份失败，文件为空"
        exit 1
    fi
    ;;

# ============================================================
# 恢复
# ============================================================
2)
    echo
    read -rp "请输入要恢复的 SQL 文件路径: " SQL_FILE
    [[ ! -f "$SQL_FILE" ]] && { echo "❌ 文件不存在"; exit 1; }

    echo "⚠️  即将执行数据库恢复操作"
    read -rp "是否继续？[yes/NO]: " CONFIRM
    [[ "$CONFIRM" != "yes" ]] && abort

    read -rp "是否需要自动创建数据库？[y/N]: " AUTO_CREATE

    if [[ "$AUTO_CREATE" =~ ^[Yy]$ ]]; then
        read -rp "请输入数据库名: " DB_NAME
        [[ -z "$DB_NAME" ]] && abort

        MYSQL_PWD="$DB_PASS" \
        "${MYSQL_BASE_CMD[@]}" -e "CREATE DATABASE IF NOT EXISTS \`$DB_NAME\` DEFAULT CHARACTER SET utf8mb4;"
        MYSQL_PWD="$DB_PASS" \
        "${MYSQL_BASE_CMD[@]}" "$DB_NAME" < "$SQL_FILE"
    else
        MYSQL_PWD="$DB_PASS" \
        "${MYSQL_BASE_CMD[@]}" < "$SQL_FILE"
    fi

    echo "✅ 数据库恢复完成"
    ;;

q|Q)
    exit 0
    ;;

*)
    echo "❌ 无效选择"
    exit 1
    ;;
esac

