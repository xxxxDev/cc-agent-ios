<p align="center">
  <img src=".github/assets/icon.png" width="128" alt="CC Agent 圖示">
</p>

<h1 align="center">CC Agent for iOS</h1>

<p align="center">
  <b>把你的 CC Agent 工作空間變成原生 iPhone 與 iPad app。</b><br>
  自架 CC Agent 伺服器的 SwiftUI 用戶端，用你自己的 Xcode 建置與簽章。
</p>

<p align="center">
  <a href="README.md">English</a> · 繁體中文
</p>

## 這是什麼

[CC Agent](https://github.com/xxxxDev/cc-agent) 在你自己的 Mac 上執行 Claude Code agent，並在瀏覽器提供聊天介面。這是同一個 app 的 iPhone 與 iPad 原生版。它用和網頁版相同的 API 連你的 CC Agent 伺服器，外觀照網頁版，也能在 Apple 晶片的 Mac 上執行（Xcode 的「My Mac (Designed for iPad)」）。

它只是用戶端。你的 agent、它們的檔案與你的帳號都留在執行 CC Agent 的那台電腦上。

## 功能

- **Agents：** 列表可釘選、排序、搜尋；開始、暫停、重啟並顯示狀態燈；新增 agent；檢視與修改 Profile、模型與 Effort。
- **聊天：** 文字、照片、影片與檔案，agent 傳來的各種卡片，引用回覆、提及、斜線指令，搜尋訊息並跳到該則。
- **聊天旁的面板：** 待辦事項、檔案、用量、對話紀錄與終端機；手機上以面板開啟，寬螢幕放在側欄。
- **群組、排程與報告：** 群組聊天室、排程與執行紀錄、存取報告與診斷報告。
- **終端機：** agent 的終端機，以及 SSH 與 SFTP 主機，支援分頁與分割畫面。
- **Peer link：** 和另一台已配對 CC Agent 上的 agent 聊天。
- **設定與管理：** 密碼、兩步驟驗證、裝置、QR code 登入、外觀、使用者、安全與導覽按鈕。
- **寬螢幕：** iPad 或 Mac 使用網頁版的電腦版面，有可收合的側欄、鍵盤快捷鍵與觸控板滑動。
- 英文與繁體中文，淺色與深色。

## 實際畫面

<p align="center">
  <img src=".github/assets/screens/phone-agents-zh-TW.png" width="300" alt="iPhone 上的 Agents 列表">
  <img src=".github/assets/screens/phone-chat-zh-TW.png" width="300" alt="iPhone 上和 agent 的聊天">
</p>

## 需求

- 一台 [CC Agent](https://github.com/xxxxDev/cc-agent) 伺服器。app 以 2026.12.20 版檢查過。
- 要自己建置的話：裝有 Xcode 與 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 的 Mac。app 以 Xcode 27.3 建置，較舊版本沒有測試過。
- iOS 18 以上的 iPhone 或 iPad，或 Apple 晶片的 Mac。
- 用來簽章的 Apple ID。免費帳號也可以，但 app 7 天後就打不開，要重新安裝。
- 手機不在 Mac 旁邊使用時：CC Agent 要能用 HTTPS 從公開網址連到，並在伺服器設定 `CC_AGENT_PUBLIC_ORIGIN`。

## 快速開始

每個 release 也附未簽章的 IPA `cc-agent-ios-<版本>.ipa`，可以用側載工具以你自己的 Apple ID 簽章安裝，再接下面第 3 步。這條路沒有在每個側載工具上檢查過；本專案檢查的是從原始碼建置：

```sh
git clone https://github.com/xxxxDev/cc-agent-ios.git
cd cc-agent-ios
brew install xcodegen
xcodegen generate
open CCAgent.xcodeproj
```

1. 在 `Config/Signing.xcconfig` 把 `DEVELOPMENT_TEAM` 設成你的 Team ID（Xcode 的 Settings、Accounts），`APP_BUNDLE_ID` 設成你自己的識別碼，再執行一次 `xcodegen generate`。
2. 接上 iPhone，選它當執行目標，按 Run。在手機的「設定、隱私權與安全性」打開「開發者模式」，再到「設定、一般、VPN 與裝置管理」信任你的開發者憑證。
3. 打開 app，輸入你的 CC Agent 網址（例如 `https://cc-agent.example.com`）並登入。

用模擬器時，在同一台 Mac 執行 CC Agent，網址輸入 `http://localhost:4280`。

## 限制

- **沒有推播、通行密鑰登入，也不能用 https 連結打開 app。** 這些需要付費的 Apple Developer Program 會員與伺服器端設定，本專案沒有包含。請用密碼加兩步驟驗證碼或 QR code 登入；在網頁建立的通行密鑰可以在設定裡查看與刪除。`ccagent://` 連結可以打開 agent、群組與分頁。
- **沒有 App Store 或 TestFlight 版本。** 每個 release 附一個未簽章的 IPA，用你自己的 Apple ID 簽章安裝，或從原始碼自己建置。終端機用了 WebKit 的私有方法來叫出鍵盤，所以這個 app 原樣無法送審 App Store。
- **網址檢查：** app 只在 `localhost` 或 `127.0.0.1` 接受 http，其他網址都要 https。伺服器只回應它的公開網址，以及它自己那台電腦上的 `localhost` 或 `127.0.0.1`。用區網 IP 連線會被拒絕；app 會顯示錯誤，不會自動幫你改網址。
- **主要在模擬器上檢查。** 影音播放、相機與觸控手勢要靠真機，檢查得比較少；歡迎開 issue 說明你看到的情況。

## 安全

app 把登入狀態與這台裝置的登入金鑰存在 iOS 鑰匙圈，登出時兩者都會刪除，也只連你輸入的伺服器。見 [SECURITY.md](SECURITY.md)。

## 參與貢獻

歡迎簡短、聚焦的 pull request。見 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 授權

程式碼以 [MIT License](LICENSE) 釋出。圖示與角色圖不在此授權內，見 [BRAND.md](BRAND.md)。第三方元件保留各自的授權，見 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

CC Agent for iOS 是獨立專案，並非由 Anthropic 或 Apple 製作，也與其沒有關係或背書。Claude 與 Claude Code 是 Anthropic 的商標。Apple、iPhone、iPad 與 Xcode 是 Apple Inc. 的商標。

由 [V-AX](https://v-ax.com) 製作。
