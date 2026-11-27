# 第三者ライブラリのライセンス

配布ファイルに含まれる第三者ライブラリには、各ライブラリのライセンスが適用されます。リリースページの `third-party-notices.zip` にネイティブライブラリのライセンスと通知を収録しています。FlutterとDartパッケージの通知は、アプリ内の `flutter_assets/NOTICES.Z` にあります。

## Android

- **jcifs-ng 2.1.10** — GNU LGPL 2.1。[上流プロジェクト](https://github.com/AgNO3/jcifs-ng) と [対応するソース](https://repo.maven.apache.org/maven2/eu/agno3/jcifs/jcifs-ng/2.1.10/jcifs-ng-2.1.10-sources.jar)。同じソースをリリースページでも配布します。アプリは未改変のMaven成果物を使用しています。
- **Apache Commons Compress、Commons IO、Commons Lang** — Apache License 2.0。
- **Bouncy Castle** — Bouncy Castleライセンス。
- **SLF4J** — MIT。

jcifs-ngを変更してアプリを再ビルドするには、変更版をMavenリポジトリへ発行し、`android/settings.gradle.kts` の依存リポジトリと `android/app/build.gradle.kts` のjcifs-ngの依存宣言を変更してください。READMEのビルド手順で自分のAPKを作れます。jcifs-ngの改変をデバッグする目的でのリバースエンジニアリングも可能です。

## WindowsとAndroid

**PDFium** — 上流はBSD 3-Clauseライセンスです。[PDFium Binariesの配布元](https://github.com/bblanchon/pdfium-binaries/releases/tag/chromium%2F8125)にあるバイナリを `pdfrx` が利用しています。PDFiumに含まれる各コンポーネントの通知は上記の配布ZIPに収録しています。
