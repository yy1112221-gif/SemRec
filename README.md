# SemRec — セミナー記録 / 세미나 기록 / Seminar Recorder

**[⬇ SemRec.zip](https://github.com/yy1112221-gif/SemRec/releases/latest/download/SemRec.zip)** · macOS 26+

## 日本語

Zoom・Teams・Google Meet などのオンラインセミナーや授業の音とスライドを記録し、Mac の中で文字起こしして PDF の議事録にするアプリです。録音や文字起こしがインターネットに送られることはありません。

1. 上のリンクから zip をダウンロードして開き、SemRec を「アプリケーション」フォルダに入れます。
2. 開くと警告が出ます（Apple の有料開発者プログラムを使わない個人制作のアプリのため）。「完了」を押します。
3. 「システム設定」→「プライバシーとセキュリティ」の下のほうにある「このまま開く」を押します。

- 言語が混ざる会話は「自動」を選ぶと、日本語・英語・韓国語を区間ごとに聞き分けます。スペイン語は「スペイン語」、混ざるなら「自動 + スペイン語」を選びます。
- Zoom・Teams でブレイクアウトルームに移っても記録を続け、会議が終わると自動で止まります。
- 休憩のときは「一時停止」、終わったら「記録を終了」。議事録がどこまでできたかも表示します。

アップデート: SemRec を終了し、新しい zip の SemRec で置き換えてください。記録と設定は残ります。

## 한국어

Zoom·Teams·Google Meet 등 온라인 세미나와 수업의 소리와 슬라이드를 기록하고, Mac 안에서 받아써서 PDF 회의록으로 만드는 앱입니다. 녹음과 대본은 인터넷으로 보내지 않습니다.

1. 위 링크에서 zip을 받아 열고, SemRec을 「응용 프로그램」 폴더에 넣습니다.
2. 열면 경고가 나옵니다 (Apple 유료 개발자 프로그램을 쓰지 않은 개인 제작 앱이기 때문). 「완료」를 누릅니다.
3. 「시스템 설정」→「개인정보 보호 및 보안」 아래쪽의 「그래도 열기」를 누릅니다.

- 말이 섞이면 「자동」을 고르세요. 일본어·영어·한국어를 구간마다 구분합니다. 스페인어는 「스페인어」, 섞이면 「자동 + 스페인어」를 고르세요.
- Zoom·Teams에서 소회의실로 옮겨도 기록이 이어지고, 회의가 끝나면 자동으로 멈춥니다.
- 쉬는 시간에는 「일시정지」, 끝나면 「녹화 종료」. 회의록이 어디까지 됐는지도 보여 줍니다.

업데이트: SemRec을 종료하고 새 zip의 SemRec으로 바꿔 넣으세요. 기록과 설정은 남습니다.

## English

Records the sound and slides of online seminars, classes and meetings, transcribes them on your Mac and makes PDF minutes. Recordings and transcripts are never sent over the internet.

1. Download the zip above, open it, and move SemRec to the Applications folder.
2. macOS will warn you the first time, because this is a personal app made without Apple's paid developer program. Press Done.
3. Go to System Settings › Privacy & Security, scroll down, and press "Open Anyway".

- Choose "Auto" when languages are mixed: it tells Japanese, English and Korean apart section by section. For Spanish, choose "Spanish", or "Auto + Spanish" if it is mixed.
- Keeps recording when you move to a breakout room in Zoom or Teams, and stops by itself after the meeting ends.
- Pause for breaks and End when it is over. You can see how far the minutes have got.

To update: quit SemRec and replace it with the one in the new zip. Your records and settings stay.

---

- Intel Mac: recording works, transcription is untested. / Intel Mac では文字起こしは未確認です。
- Do not use it where recording is forbidden. / 録音が禁止されている場では使わないでください。
- Build: `zsh build_app.sh` (Xcode command line tools, macOS 26 SDK)
- Title font: Jua, SIL Open Font License 1.1 (`app/fonts/Jua-OFL.txt`)
