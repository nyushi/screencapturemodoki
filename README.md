# ScreenCaptureModoki

「もどき」シリーズのスクリーンショット用メニューバーアプリです。⌃⌥⌘A で範囲を選び、カーソル近くのサムネイルからそのままコピーできます。矢印・直線・文字を加えてからコピーすることもできます。

## インストール

配布版は **Apple Silicon 搭載の Mac、macOS 14 Sonoma 以降**に対応します。Apple Development 証明書で署名しており、Apple の公証は受けていません。macOS が起動を制限する場合があります。

[Homebrew](https://brew.sh/) で [nyushi/tap](https://github.com/nyushi/homebrew-tap) を追加してインストールします。

```sh
brew tap nyushi/tap
brew install --cask nyushi/tap/screencapturemodoki
open /Applications/ScreenCaptureModoki.app
```

手動で導入する場合は [Releases](https://github.com/nyushi/screencapturemodoki/releases/latest) から ZIP をダウンロードし、展開したアプリを「アプリケーション」に移動して起動します。

## 初回設定

1. メニューバーのモノクロカメラ（撮影枠）アイコンから「Capture Region…」を選びます。システム設定の「プライバシーとセキュリティ」→「画面収録」（OS によっては「画面とシステムオーディオ録音」）で ScreenCaptureModoki をオンにします。
2. 再起動を求められた場合はアプリを終了して開き直します。カメラメニューの「Screen Recording」で許可状態を確認できます。
3. 自動スクロールを使う場合のみ「アクセシビリティ」を許可してください。矩形撮影のみの場合は不要です。「Capture Scrolling Window…」または「Accessibility (Not Granted)…」を選ぶと案内が表示されます。案内の「Open System Settings」からシステム設定を開き、ScreenCaptureModoki をオンにしてください。一覧にない場合は案内の「Show in Finder」で使用中のアプリを確認できます。許可を検出すると案内は自動で閉じます。案内を閉じた場合、または2分経過した場合は定期確認を停止します。必要なら改めて案内を開いてください。

撮影には macOS 標準の screencapture を使用します。一時 PNG は読み込み処理の終了時に削除します。アプリから画像を外部に送信する処理はありません。

## ログイン時の自動起動

メニューバーの「Launch at Login」を選ぶと、次のログインからメニューバーに常駐します。初期状態はオフです。チェックが付いた項目を再選択すると解除できます。「Approval Required」と表示された場合は選択してシステム設定を開き、許可してください。設定は macOS が管理し、自動起動しても画面撮影やスクロール撮影は開始しません。

更新後にチェックが付いているのに起動しない場合は、インストール先のアプリで「Repair Launch at Login」を一度選び、現在のコピーを再登録します。「Open Installed App」と表示されたら、そのコピーを終了し「アプリケーション」内の本体を開いてください。「Retry」は登録の再試行です。再登録後も「Approval Required」が出る場合はシステム設定で許可します。

## 更新と削除

カメラメニューの「Quit ScreenCaptureModoki」でアプリを閉じてから更新します。

```sh
brew update
brew upgrade --cask nyushi/tap/screencapturemodoki
open /Applications/ScreenCaptureModoki.app
```

削除する場合は「Launch at Login」のチェックを解除（許可待ちの場合はシステム設定で解除）してから終了し、 `brew uninstall --cask nyushi/tap/screencapturemodoki` を実行します。

## 矩形撮影

1. ⌃⌥⌘A を押してキーを離し、範囲をドラッグします。Esc でキャンセルできます。Shottr とキーが重なる場合はメニューの「Capture Region…」からも使えます。
2. カーソルの近くに表示されるサムネイル（画像サイズはピクセル表示）で「Copy」を押すと PNG がクリップボードに入り、ポップアップが閉じます。
3. 「Edit」では上部ツールバーの Line / Arrow / Text から描画ツールを選びます。直線と矢印はドラッグ、文字は配置する左下の位置をクリックして入力します。色は描画前に選択します。⌘Z で取り消し、⌘C または「Copy」で注釈込みの画像をコピーします。拡大縮小はピンチ操作です。⌘W で編集画面を閉じます。閉じると編集内容は破棄されます。

未コピーのスクリーンショット・編集中の画像を勝手に閉じません。プレビューは最大8枚、推定画像保持量は合計512 MiBまでです。上限に達した場合はコピーまたは閉じてから再撮影してください。画像の実メモリ使用量を保証する値ではありません。撮影とPNGエンコードは一度に1件ずつ処理します。

## スクロール撮影（試験機能）

初回の「Capture Scrolling Window…」ではアクセシビリティの許可案内が表示されます。「Open System Settings」を押し、ScreenCaptureModoki をオンにしてください。許可を検出しても撮影は自動で始まりません。対象ウィンドウを手前に出し、取り込みたい開始位置まで移動してから、カメラメニューの「Capture Scrolling Window…」をもう一度選び、スクロールする領域内をクリックします。画面収録の許可は別途必要です。

ウィンドウ全体を撮影しながら下方向に自動スクロールします。撮影中は対象を動かさず、途中で止める場合は Esc を押してください。停止時までに結合できた画像が表示されます。撮影後のスクロール位置は元に戻りません。

最大32枚、合成上限は約6500万画素（辺の長さは32768画素まで）です。画像バッファの使用量や既存プレビューの容量によって早めに停止する場合があります。撮影全体は最大3分（矩形撮影の選択は最大2分）で停止します。変化がない場合や重なりを検出できない場合も終了します。余白や繰り返しが多いページ、動画、遅延読み込み、固定サイドバー、独自のスクロール動作がある画面では、途中終了や継ぎ目のずれが起こり得ます。

## ビルドとテスト

Xcode または Command Line Tools の Swift を使用します。外部パッケージは不要です。更新時も同じ署名を使うため、`security find-identity -v -p codesigning` で確認した Apple Development 証明書の SHA-1 を `.signing-identity` に1行で保存します。環境変数 `CODE_SIGN_IDENTITY` でも指定できます。署名できない場合はビルドを停止します。

```sh
./build.sh
swiftc -module-cache-path .cache Stitch.swift Editor.swift AccessibilityPermissionWindow.swift StatusIcon.swift LoginItem.swift CaptureSafety.swift Tests.swift -o .cache/tests
.cache/tests --window-test # UI は表示せず、ライト・ダークのレイアウトを検証
```

### 配布準備

公開配布する場合は、明示した証明書で署名・厳密検証した新規ステージングのアプリからアーカイブを作成し、展開後に `codesign --verify --strict` で再検証します。稼働中・Finder で操作したアプリのコピーをそのまま配布しないでください。Apple Development 署名は Developer ID による署名・公証とは異なります。`.signing-identity` や秘密鍵は Git 管理に含めないでください。

アプリアイコンのベクター原稿は `Resources/AppIcon.svg`、配布時のアイコンは `Resources/AppIcon.icns` です。ビルド時に配布用アイコンをバンドルへコピーしてから署名します。メニューバーのモノクロアイコンは変更しません。
