#!/bin/bash

echo "🔧 开始修复中文输入法（Fcitx5）..."

# 安装所需组件
sudo apt update
sudo apt install -y fcitx5 fcitx5-config-qt fcitx5-chinese-addons fcitx5-pinyin fcitx5-frontend-gtk3

# 设置环境变量
XPROFILE="$HOME/.xprofile"
echo "📝 设置环境变量到 $XPROFILE"
cat << EOF > "$XPROFILE"
export GTK_IM_MODULE=fcitx
export QT_IM_MODULE=fcitx
export XMODIFIERS="@im=fcitx"
export DefaultIMModule=fcitx
EOF

# 配置默认输入法为 pinyin
mkdir -p ~/.config/fcitx5
PROFILE_FILE="$HOME/.config/fcitx5/profile"
if [ ! -f "$PROFILE_FILE" ]; then
    echo "📝 创建输入法 profile 配置..."
    cat << EOF > "$PROFILE_FILE"
[Groups/0]
Name=Default
Default Layout=us
DefaultIM=pinyin
EnabledIMList=pinyin,key-us

[GroupOrder]
0=Default
EOF
else
    sed -i 's/^DefaultIM=.*/DefaultIM=pinyin/' "$PROFILE_FILE"
fi

# 启动 fcitx5
echo "🚀 重启 Fcitx5 输入法框架..."
fcitx5 -r

echo "✅ 修复完成！请注销或重启系统后生效。"

