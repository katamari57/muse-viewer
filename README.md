# Muse成果物ビューア

Windowsで、端末やSMB共有フォルダーにある画像・動画・音声をまとめて閲覧できるアプリです。

<img src="assets/branding/app-icon.png" alt="Muse成果物ビューアのアイコン" width="120">

## 機能

- 複数のルートフォルダーを登録し、サブフォルダーの成果物もサムネイル付きのグリッドで一覧表示できます。
- フォルダーツリーやパンくずで表示範囲を選べます。ファイル名での検索、更新日時や名前での並べ替え、お気に入りに対応しています。
- 画像はウィンドウ内で開き、左右キーまたは画面の左右クリックで前後に移動できます。Esc または × で一覧に戻ります。
- 動画・音声はアプリ内で再生、一時停止、シークができます。
- 対応形式は画像（JPG、JPEG、PNG、GIF、WebP、BMP）、動画（MP4、MOV、WebM、MKV）、音声（MP3、WAV、M4A、FLAC、OGG）です。

## 使い方

1. ホームの「登録フォルダー」の追加ボタンから、成果物が入ったルートフォルダーを登録します。SMB共有はサーバー名またはIPアドレスを入力して選びます。
2. 登録したフォルダーを選び、グリッドのサムネイルをクリックして成果物を開きます。

## Windows版のビルド

Flutter SDKと、Visual Studioの「C++によるデスクトップ開発」ワークロードを用意してください。アプリのディレクトリで次のコマンドを実行します。

```sh
flutter pub get
flutter build windows --release
```

生成先は `build/windows/x64/runner/Release/muse_viewer.exe` です。

## フォーク元とライセンス

フォーク元は [うちの書庫（katamari57/uchino-shoko）](https://github.com/katamari57/uchino-shoko) です。

ソースコードは [MITライセンス](LICENSE) で提供します。同梱ライブラリについては [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) を参照してください。
