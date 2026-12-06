# 変更履歴（mitsuishi-dev）

`plugins/mitsuishi-dev/` を変えたら、plugin.json と marketplace.json の `version` を上げ、この先頭に 1 行足す（CI で検査）。

- 2.5.25 (2026-12-06) gstack の毎日の更新が、作業コピーの追跡中のファイルの変更（setup が書き直す docs/context-bill.md など）で checkout に止まり失敗し続けるのを直す: checkout が失敗したときだけ git stash で自動退避してやり直す（未追跡のファイルは触らない）
- 2.5.24 (2026-12-04) 上流の固定を上げる: gstack 3acc02f→30697d0
- 2.5.23 (2026-12-03) 上流の固定を上げる: gstack a7ae510→3acc02f
- 2.5.22 (2026-12-02) 上流の固定を上げる: gstack 9504650→a7ae510
- 2.5.21 (2026-11-30) 上流の固定を上げる: gstack 0b7af8a→9504650
- 2.5.20 (2026-11-29) 上流の固定を上げる: gstack 778934c→0b7af8a
- 2.5.19 (2026-11-28) 上流の固定を上げる: gstack 306ff23→778934c
- 2.5.18 (2026-11-27) 上流の固定を上げる: gstack e6dd567→306ff23
- 2.5.17 (2026-11-26) 上流の固定を上げる: gstack ccd80de→e6dd567
- 2.5.16 (2026-11-25) 確認（[careful]）が出ない書き方の対象に、別のシェル・プロセスを起こす／止めるコマンド（Start-Process・Stop-Process・taskkill・kill など）を追加（削除だけが対象で、dev サーバの起動し直しで確認が 2 回出たため）。ワークフロー規則に 1 行、宣言していないセッションの注入文にも追記
- 2.5.15 (2026-11-23) 上流の固定を上げる: gstack d8abe59→ccd80de
- 2.5.14 (2026-11-22) gstack の事故防止の確認（[careful]）が出ないコマンドの書き方を決まりに追加（「こういうのは自動で許可してほしい」の声を受けて。確認は切らず、変数や展開を通した削除を長いコマンドに混ぜない・一時ファイルは消さずに残すかパスを直接書いた短いコマンドで別に消す）。ワークフロー規則に 1 節、宣言していないセッションの注入文に 1 行
- 2.5.13 (2026-11-22) 上流の固定を上げる: gstack 41729a0→d8abe59
- 2.5.12 (2026-11-21) 上流の固定を上げる: gstack 8586794→41729a0
- 2.5.11 (2026-11-20) 上流の固定を上げる: gstack f79a890→8586794
- 2.5.10 (2026-11-19) 上流の固定を上げる: gstack 2373714→f79a890
- 2.5.9 (2026-11-18) 上流の固定を上げる: gstack 5dcd76b→2373714
- 2.5.8 (2026-11-17) 上流の固定を上げる: gstack 0326b14→5dcd76b
- 2.5.7 (2026-11-16) 上流の固定を上げる: gstack 81fb900→0326b14
- 2.5.6 (2026-11-15) 上流の固定を上げる: gstack 654ad4b→81fb900
- 2.5.5 (2026-11-14) 上流の固定を上げる: gstack 4414f4c→654ad4b
- 2.5.4 (2026-11-13) 上流の固定を上げる: gstack b1f7830→4414f4c
- 2.5.3 (2026-11-12) 上流の固定を上げる: gstack f0cd9f8→b1f7830
- 2.5.2 (2026-11-11) 上流の固定を上げる: gstack 6b32714→f0cd9f8
- 2.5.1 (2026-11-10) 上流の固定を上げる: gstack b1702ee→6b32714
- 2.5.0 (2026-11-10) **社員向け: 社内の決まりは既定で無効に変わった**（「全部が遅い」の声を受けて）。何も言わなければ、メインが直接コードを直してよく、実行役への委譲や gstack の工程も省いて進む（CLAUDE.md に社内の決まりに従うと書いていても、宣言が無ければ無効。CLAUDE.md は「宣言したときだけ」に直す）。社内の決まりで進めるときはプロンプトの先頭に /mitsuishi-dev:workflow と打つ（そのセッションだけ有効になり、依頼の作業を /autoplan から /design-review まで聞かずに回す。compact の後も続く。/clear・resume の後は打ち直す）。戻すときは /mitsuishi-dev:light。切り替えたことは画面に 1 行出る。EDIT-002・SKILL-001・AGENT-001・AGENT-002 と gstack の裏の導入・更新は既定でも効く。管理者は管理設定の env に MITSUISHI_DEFAULT=full を入れると既定を有効に戻せる。workflow スキルは利用者だけが呼ぶ形（disable-model-invocation）にし、light スキルを追加
- 2.4.5 (2026-11-10) 上流の固定を上げる: gstack b615592→b1702ee
- 2.4.4 (2026-11-09) フック skill-reminder を追加: /review・/cso・/autoplan・/qa・/design-review を呼ぶ瞬間（Skill の起動とプロンプト先頭のスラッシュコマンド）にその段の社内の決まりを 1〜2 行添え、Skill の gstack-upgrade は止める（MITSUISHI-SKILL-001）。MITSUISHI_HOOKS_OFF に skill-reminder を追加。Windows で Git・Node.js・Bun が足りないときの gstack の状態行に、足りないものだけを入れる winget の 1 行を載せる
- 2.4.3 (2026-11-09) 上流の固定を上げる: gstack 3742ee9→b615592
- 2.4.2 (2026-11-09) gstack の導入・毎日の更新を、git のリポジトリの外（フォルダなしを含む）で始めたときも行う（git コマンドがあれば。編集ガードは今まで通りリポジトリの中だけ）
- 2.4.1 (2026-11-09) superpowers を上流（obra/superpowers 22f0b46、7.0.2）の写しとして plugins/superpowers/ に同梱し、相対パスで配る（外部の GitHub から別に clone する url 形式が社員の PC で入らなかったため）。固定の sha はルートの upstream-pins.json、bump-upstream は上流の version が今の写しより semver で大きいときだけ中身を丸ごと置き換える（semver の比較は scripts/lib/semver.mjs に切り出す）。禁止語の検査から上流の写しを外す。ワークフローの「更新」の記述を合わせる
- (版は上げない) superpowers の固定を github 形式から url（HTTPS）形式に変更（SSH の鍵が無い PC で入らないため）、bump-upstream を url 形式に対応、README に Git for Windows とプラグインの有効化を追記
- 2.4.0 (2026-11-08) gstack の導入・更新が失敗・注意の状態なら利用者の画面に 1 行出す（systemMessage）、ワークフローにトークンの節約の作法を追加、上流の固定を上げる PR を CI が通ったら自動で取り込む（auto-merge）
- 2.3.1 (2026-11-07) 普段使いで当たる不具合を直す: BOM 付きのエージェント定義の frontmatter を読む、model 省略時のプロジェクトの定義を cwd から git のルートまで上って探す、MITSUISHI_GSTACK_TIMEOUT が正の整数でなければ既定に戻す。DECISIONS に既知の限界を追記
- 2.3.0 (2026-11-07) /review の指摘を直す: Claude の設定とエージェント定義の編集を止める（MITSUISHI-EDIT-002）、2 行の例外に 300 バイトの上限、文書の例外を VERSION・CHANGELOG・TODOS の完全一致（.md・.txt 付き）に、パスを切り詰めずに判定、不正な JSON（生の制御文字）を読めないとして扱う、advisor として通すのは advisor と mitsuishi-dev:advisor だけ・model 省略時は定義の model で判定、拒否文と注入文から止め方を外す、MITSUISHI_HOOKS_OFF の 0・false・no・off・none は止めない、フックを速く（JSON を 1 回だけ読む）、gstack の更新の判定（HEAD が固定と違えばすぐ・同じなら 24 時間ごとに設定だけ）・打ち切り（導入 900 秒・更新 300 秒）・ロックの取り直し・.git の古いロックの片付け・自分で入れた gstack の上書きの知らせ、管理設定に CLAUDE_CODE_SUBAGENT_MODEL=opus、上流の固定を上げる PR は superpowers の version が変わったときだけ・compare のリンク・BUMP_TOKEN 必須、gitleaks は本体を直接実行、action を sha で固定。2 回目の /review の直し: MITSUISHI-EDIT-002 の対象を .claude/plugins の下・.claude.json・.mcp.json・このプラグイン自身・.git の下・切り詰めたパスに広げ、判定の前にパスを正規化（\・//・/./・..・末尾のドットと空白・代替データストリーム・大文字小文字）、model 省略時の定義は frontmatter の name で探す（サブフォルダ・~/.claude/plugins の各プラグイン・名前空間つきはそのプラグインだけ・YAML のコメントと引用符を除く）、gstack のロックは持ち主の PID が生きていれば古くない・状態はロックの後に読み直す・状態ファイルの書き込みはやり直してログに残す・.git の古いロックの片付けはロックを持つときだけ・裏の起動に setsid、上書きの知らせに --depth 1 の浅い取得、JSON の入力を gawk では一括で読む
- 2.2.0 (2026-11-07) 停止を MITSUISHI_HOOKS_OFF に一本化、編集ガードを git の中だけに、gstack の導入・更新を裏で固定の sha に、superpowers を sha で固定、CI と上流の固定を上げる PR を追加
