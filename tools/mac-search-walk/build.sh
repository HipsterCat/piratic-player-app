#!/bin/zsh
# build.sh <name>: from a tree with walk.patch applied, builds /tmp/kp-searchtest/<name>.app
W=${0:A:h}; cd $W/../.. || exit 1
DD=${DERIVED:-/tmp/kp-dd-walk}; LOG=/tmp/kp-walk-build.log
xcodebuild -scheme Piratic -destination 'platform=macOS,arch=arm64' -derivedDataPath $DD -skipMacroValidation CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO build > $LOG 2>&1 || { grep -E "error:" $LOG | sort -u | head; exit 1; }
A=/tmp/kp-searchtest/$1.app
mkdir -p /tmp/kp-searchtest; [ -d $A ] && rm -r $A
cp -cR $DD/Build/Products/Debug/Piratic.app $A
rm -f $A/Contents/embedded.provisionprofile
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.soda.kinopub.searchtest" $A/Contents/Info.plist
/usr/libexec/PlistBuddy -c "Delete :CFBundleURLTypes" $A/Contents/Info.plist 2>/dev/null
codesign --force --deep --entitlements $W/ent.plist --sign - $A 2>&1 | tail -1
echo built $A
