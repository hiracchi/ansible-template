#!/bin/bash

# YAML ファイル(既定は group_vars/all.yml)内の Vault 暗号化された値
# (password や private_key など)を復号して標準出力に表示するスクリプト。
# ファイル全体ではなく特定の変数だけを暗号化する運用(scripts/encrypt-string.sh)のため、
# ファイル単位の ansible-vault view/decrypt はこのファイルには使えない(先頭が Vault ヘッダーではないため)。
# また、ansible-core 2.22 以降は ansible localhost -m debug の出力で Vault の値が
# $REDACTED$ に伏せられるため、yaml_vault_inplace.py raw で '!vault |' ブロックを取り出し、
# インデントを除いて標準入力で ansible-vault decrypt --output - に渡して復号する。
#
# カレントディレクトリに .vault_password というファイルが存在すればそのファイルをパスワードファイルとして使用する。
# 存在しない場合は --ask-vault-pass でパスワードを入力する。
# 平文の値だった場合は、暗号化されていない旨を標準エラー出力に通知し、値をそのまま表示する。
# 復号値はファイルへ書き出さない。
#
# 例: ./scripts/decrypt-string.sh provisioning_user.password
#     ./scripts/decrypt-string.sh provisioning_user.private_key
#     ./scripts/decrypt-string.sh ansible_password inventory/bootstrap.yml
#     ./scripts/decrypt-string.sh system_users_list.toshi.password   (system_users_list は user: 名 で引く)
#     ./scripts/decrypt-string.sh 'system_users_list[0].password'    (リストは [番号] でも指定可)

usage() {
    echo "Usage: $0 <variable_path> [yaml_file]"
    echo "  yaml_file を省略すると group_vars/all.yml を読む"
    echo "  e.g. $0 provisioning_user.password"
    echo "       $0 provisioning_user.private_key"
    echo "       $0 ansible_password inventory/bootstrap.yml"
    echo "       $0 system_users_list.toshi.password     (system_users_list は user が toshi の項目)"
    echo "       $0 'system_users_list[0].password'      (リストは [番号] でも指定可)"
    echo "復号した値は平文で画面に表示されます。"
}

case "${1:-}" in
    "" | -h | --help)
        usage
        [ $# -eq 0 ] && exit 1
        exit 0
        ;;
esac

if [ $# -lt 1 ] || [ $# -gt 2 ]; then
    usage
    exit 1
fi

VAR_PATH="$1"
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
HELPER="${SCRIPT_DIR}/yaml_vault_inplace.py"
TARGET_FILE="${2:-group_vars/all.yml}"
ANSIBLE_VAULT_PASSWORD_FILE=".vault_password"

if [ ! -f "$TARGET_FILE" ]; then
    echo "ファイルが見つかりません: $TARGET_FILE" >&2
    exit 1
fi

if [ -x "${SCRIPT_DIR}/../.venv/bin/ansible-vault" ]; then
    ANSIBLE_VAULT_BIN="${SCRIPT_DIR}/../.venv/bin/ansible-vault"
elif command -v ansible-vault >/dev/null 2>&1; then
    ANSIBLE_VAULT_BIN="ansible-vault"
else
    echo "ansible-vault が見つかりません(mise run install を実行してください)。" >&2
    exit 1
fi

VAULT_PASSWORD_ARGS=(--ask-vault-pass)
if [ -f "$ANSIBLE_VAULT_PASSWORD_FILE" ]; then
    VAULT_PASSWORD_ARGS=(--vault-password-file "$ANSIBLE_VAULT_PASSWORD_FILE")
fi

RAW_OUTPUT=$(python3 "$HELPER" raw "$VAR_PATH" "$TARGET_FILE")
RC=$?

if [ "$RC" -eq 2 ]; then
    # 平文の場合は暗号化されていない旨を stderr に出し、改行等を損なわないよう直接出力する
    unset RAW_OUTPUT
    echo "注意: ${VAR_PATH} は暗号化されていません(平文)。" >&2
    python3 "$HELPER" raw "$VAR_PATH" "$TARGET_FILE"
    RC2=$?
    [ "$RC2" -eq 2 ] && exit 0
    exit "$RC2"
elif [ "$RC" -ne 0 ]; then
    exit "$RC"
fi

if [ -z "$RAW_OUTPUT" ]; then
    echo "エラー: ${VAR_PATH} の !vault ブロックが空です。" >&2
    exit 1
fi

printf '%s\n' "$RAW_OUTPUT" | "$ANSIBLE_VAULT_BIN" decrypt "${VAULT_PASSWORD_ARGS[@]}" --output -
DECRYPT_RC=$?
unset RAW_OUTPUT

if [ "$DECRYPT_RC" -ne 0 ]; then
    echo "復号に失敗しました。" >&2
    exit "$DECRYPT_RC"
fi
