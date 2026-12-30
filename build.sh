#!/bin/zsh
# Compila y firma Approwler.app en esta carpeta.
set -e
cd "${0:a:h}"
app=.build/Approwler.app
rm -rf .build
mkdir -p $app/Contents/MacOS $app/Contents/Resources
cp Icon/AppIcon.icns $app/Contents/Resources/
cp -R Resources/es.lproj $app/Contents/Resources/
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos14.4 Sources/*.swift -o $app/Contents/MacOS/Approwler
cp Info.plist $app/Contents/Info.plist
# Una firma estable evita que macOS vuelva a pedir permisos tras cada compilación.
identity=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
codesign --force --sign "${identity:--}" $app
# Se reemplaza al final para no alterar una copia que esté abierta.
rm -rf Approwler.app
mv $app Approwler.app
rmdir .build
echo "Listo: $PWD/Approwler.app"
