# Mac App Store 向けのローカル確認

macOS でプロジェクトのルートから実行します。Xcode または Command Line Tools と、通常版の `assets/icon.icns` が必要です。

```sh
sh packaging/prepare-store.sh
```

実行するたびに `.artifacts/store-prep/build.XXXXXX/` に新しい `Ocean.app` を作ります。アドホック署名の検証後、署名から読み戻した権限を `Ocean.entitlements` と照合し、結果とパスを表示します。通常の `make` と `build/Ocean.app` はそのまま使えます。

この確認版には App Sandbox と「ピクチャ」フォルダの読み書きだけを設定します。`P` の PNG と `R` の MP4 は、どちらもシステムが返す「ピクチャ」内の `Ocean` に保存します。フォルダの選択なしでこの場所へ保存するため、読み書きの対象は「ピクチャ」全体です。写真ライブラリ、カメラ、マイク、ネットワークの権限は追加しません。

この手順は署名の静的検証までです。起動や保存の実行、Apple アカウントの使用、配布用の署名や提出は行いません。サンドボックス外の任意のパスを使う `--record`、`--png`、`--trace`、`--events` には通常ビルドを使ってください。
