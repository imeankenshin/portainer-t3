# T3 Code のエディター接続検証（2026-12-12 JST）

## Mac 上での検証

ローカルで linux/amd64 イメージをビルドした。検証時の image ID は
`sha256:a2fb8c3cd36315e8f2868d0efbac557e5262a4cf3a511922467819178aad25ab`。
T3 Code は 0.1.15、Docker Engine は 29.9.3。配布用の GHCR digest は別途確認する。

- 一時 HOME で Mac 用スクリプトを再実行し、鍵と既存設定の保持を確認した。
  `ssh -G` で両ホストの宛先、ポート、踏み台、鍵、ホスト鍵の別名と上書き設定を確認した。
  一方の接続に失敗しても他方の結果を表示するテストには SSH の代替コマンドを使った。
- 実コンテナで user（UID 1000）による公開鍵認証、Git の氏名とメール、
  Docker Engine への接続、gh の起動を確認した。root・パスワード・未登録鍵・
  削除した鍵での接続は拒否された。SSH 無効時と鍵が空の場合は待ち受けがなかった。
- 通常停止時の終了コードは 0、sshd を単独で終了させた場合は 1 だった。

## ローカルの Compose 2 環境

両環境の設定例を使い、テスト用のプロジェクト名と Docker が割り当てるサブネットで
T3 Code と Docker Engine を起動した。SSH 無効でホストポートを指定しない状態でも
両方が同時に healthy になり、コンテナ内の 22 番に待ち受けはなかった。

| 環境 | Mac から接続した公開先 | 再作成後の hostname | ホスト鍵 | 保存先 3 か所 |
| --- | --- | --- | --- | --- |
| 仕事用 | `127.0.0.1:2223` | business | 一致 | 保持 |
| 個人用 | `127.0.0.1:2224` | personal | 一致 | 保持 |

各環境に公開鍵を改行区切りで 2 件渡し、1 本目で接続して `/workspace`、
`~/.vscode-server`、`~/.zed_server` にホスト名を保存した。強制再作成後は
2 本目で接続し、3 か所とも同じ環境のホスト名を読み取れた。両環境のホスト鍵は
異なっていた。このテストで保存したのは確認用ファイルで、実際のエディター
サーバーの再利用は次の実機確認に含める。

## 実機での事前確認

12:14 JST に Umbrel への SSH と Portainer への接続を確認した。両スタックは
healthy で、更新前のイメージの digest は
`sha256:f5f7a8d9e16343dfecf519077834c4f96f572818e762c714a6a22654406febf1`。
両方とも main の `1f2a659` を参照し、イメージの上書きと受信用公開鍵の設定はなかった。
各 9 個の既存ボリュームを確認した。更新前の HTTP 応答は両方 200 で、
環境情報はそれぞれ business と personal、サーバー版は両方 0.1.13 だった。
更新前の環境 ID とボリュームの対応をローカルに控え、更新後の値と照合した。

Mac で専用鍵を生成し、既存の SSH 設定が Include 行以外変わっていないことを
確認した。実際の `ssh -G` でも両ホストが所定のポートと別々の HostKeyAlias に
解決された。更新前は踏み台から両ポートへの接続が拒否された。
Mac にインストール済みのクライアントは T3 Code Beta 0.1.15、VS Code 1.148.0、Remote - SSH 0.128.0、Zed 1.32.0。

macOS が `vscode://` を Visual Studio Code、`zed://` を Zed に渡すことを
既定ハンドラーで確認した。Portainer 2.45.5 への更新後、両スタックから
`update.code.visualstudio.com` と `zed.dev` に HTTPS で到達できた（各 HTTP 200）。

## 配布用イメージ

[配布ワークフロー](https://github.com/imeankenshin/portainer-t3/actions/runs/48924344081)
がビルド、統合テスト、スキャン、公開に成功した。Umbrel に取得した amd64
イメージの revision は `df250efb0e2bbee917cdef5cafeb1bd74ded7199`、
digest は `sha256:c22ca1a10073d8bb629af39499e2120407fb294f01d8c7f33915f970f8d283c8`。

## Umbrel への反映と実機検証

12:36〜12:46 JST に [配布用 PR #21](https://github.com/imeankenshin/portainer-t3/pull/21)
のマージ後の main（`384341a`）を Portainer から個人用、仕事用の順に反映した。
[導入手順](../../stacks/t3-code/README.md#vs-code-and-zed-over-ssh)に従って、
既存の環境変数 9 件を残し、各スタックに SSH の有効フラグ、ポート、
Mac 専用鍵の公開鍵を追加した。ホスト公開鍵を Portainer 経由と
Umbrel のループバック経由で照合し、Mac の別々の HostKeyAlias に登録した。

| 確認項目 | business | personal |
| --- | --- | --- |
| SSH の公開先 | 127.0.0.1:2223 | 127.0.0.1:2224 |
| T3 Code の版、状態 | 0.1.15、healthy | 0.1.15、healthy |
| 環境 ID、既存ボリューム | 一致、9 個保持 | 一致、9 個保持 |
| SSH からの hostname、アカウント | business、user | personal、user |
| SSH からの Docker Engine | 29.9.3 | 29.9.3 |
| VS Code Remote - SSH で README.md | 確認済み | 確認済み |
| Zed の SSH リンクで親フォルダー | 確認済み | 確認済み |
| 再作成後の両エディターの再接続 | 成功 | 成功 |

両環境で T3 Connect が有効かつ失効していないことと、Mac 用スクリプトの
再実行で両方に接続できることを確認した。別々の既存プロジェクトを選び、
各 README の SHA-256 を更新前と照合した。個人用では更新前に別途 Git の
fast-forward があったため、履歴を確認してその変更を維持した。

### エディターの接続と再作成

- Mac で `zed://ssh/user@<環境名>.local/workspace/<プロジェクト>` を開いた。
  VS Code は URL の起動だけでは接続を確認できず、Remote - SSH と
  `code --file-uri` でリモートの README を開いた。コンテナ内の各サーバーが
  監視する inode を対象ファイル・ディレクトリと照合して、接続先とパスを確認した。
- 個人用では初回に VS Code の配布先の名前解決が一度失敗した。
  Mac が取得した CLI アーカイブの実行ファイルを仕事用と SHA-256 で照合し、
  転送を手動で完了した。サーバー本体のダウンロードはその後成功した。
- 同じ公開鍵のコメントだけを環境別に変更して順に再デプロイした。両方で
  コンテナ ID が変わり、全 12 ボリュームの名前・マウント先、ホスト鍵の指紋、
  環境 ID、Git のリビジョン、README のハッシュが再作成前と一致した。
- 停止中の自動再接続は一度失敗した。起動後に VS Code は検証用の別のローカル
  プロファイルから開き直し、Zed は SSH リンクから再接続した。再び両環境の
  対象 inode の監視を確認した。VS Code は既存インストールを検出した。
  VS Code CLI とサーバーの Node、Zed Server の SHA-256、inode、サイズ、
  更新日時は再接続後もすべて一致し、実行ファイルの再取得は観測しなかった。

### T3 Code の画面からの操作

2026-12-12 JST、ユーザーが T3 Code のリモート環境から次の操作を行い、
両環境でそれぞれ意図したパスが開いたことを確認した。

| リモート環境 | ファイルの「Open in VS Code」 | フォルダーの「Open in Zed」 |
| --- | --- | --- |
| business | 目的のファイルが開いた | 目的のフォルダーが開いた |
| personal | 目的のファイルが開いた | 目的のフォルダーが開いた |
