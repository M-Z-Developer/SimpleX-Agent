#!/usr/bin/env bash
set -euo pipefail

# رابط التنزيل المباشر (Raw) من GitHub
URL="https://raw.githubusercontent.com/M-Z-Developer/SimpleX-Agent/main/SimpleXAgent.sh"

# استخراج اسم الملف تلقائيًا من الرابط
FILENAME=$(basename "$URL")

# التنزيل باستخدام curl إن وُجد، وإلا استخدام wget
if command -v curl >/dev/null 2>&1; then
    curl -fsSL -o "$FILENAME" "$URL"
elif command -v wget >/dev/null 2>&1; then
    wget -qO "$FILENAME" "$URL"
else
    echo "خطأ: يرجى تثبيت curl أو wget أولاً." >&2
    exit 1
fi

echo "تم تنزيل الملف بنجاح: $FILENAME"
