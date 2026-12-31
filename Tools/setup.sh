set -eo pipefail
if ! command -v xcodegen >/dev/null; then
  curl -fsSL https://github.com/yonaskolb/XcodeGen/releases/latest/download/xcodegen.zip -o /tmp/mochi-xcodegen.zip
  unzip -qo /tmp/mochi-xcodegen.zip -d /tmp/mochi-xg
  bin=$(find /tmp/mochi-xg -type f -name xcodegen | head -n1)
  chmod +x "$bin"
else
  bin=$(command -v xcodegen)
fi
mkdir -p Art/Assets.xcassets/AppIcon.appiconset
swift Tools/Icon.swift
echo '{"info":{"author":"xcode","version":1}}' > Art/Assets.xcassets/Contents.json
echo '{"images":[{"filename":"Icon.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}' > Art/Assets.xcassets/AppIcon.appiconset/Contents.json
"$bin" generate
