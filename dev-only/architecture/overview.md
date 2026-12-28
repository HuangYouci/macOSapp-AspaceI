# AspaceI 架構概覽

最後更新日期：2026-12-28

對應功能／commit：任務管理側欄改成卡片（對話狀態、其他視窗、⌃數字切換、收成一條、縮圖照比例）、任務管理側欄以執行中的 App 為準、側欄可調寬、視窗自動填滿工作區（分支 20261228-task-mode-workspace）；結束 App 前先還原任務管理的視窗、額度請求失敗的原因記進系統紀錄（26.12.25）；Antigravity 額度一律顯示 Gemini，摘要沒有 Gemini 群組時改取逐模型比例；實例登入自動偵測（Claude 讀桌面版 token 快取、Codex 讀實例 auth.json，實例登入的帳號 AspaceI 不再換新）；任務管理拿掉快捷鍵與子頁、改在設定主頁選螢幕按開始；螢幕全黑只在按下滑鼠或按鍵時結束；螢幕全黑（設定 > 一般）；任務管理側欄加上重置倒數、忙碌的 App 不再從側欄掉出去；複本有程序在跑時不換掉（Dock 幽靈格）；任務管理跟著螢幕互換換過去；任務管理模式（設定 > 一般）、螢幕互換（設定 > 一般）、設定頁收成二級頁；移除 GitHub Copilot；用量分頁（見 `usage-stats/overview.md`）；popup 捲動區貼齊四邊（上下列改為安全區列）、實例執行狀態改在背景更新；menu bar 帳號數量不設上限、額度類型可選（段／週／月／段+週／最少）、帳號或實例變更時重做未執行實例的圖示；Claude 實例（含預設）不顯示自己的 menu bar 圖示；複本受「App 管理」保護改為重新複製而非原地重畫圖示、從 Dock 點複本時叫出已在跑的實例；同平台實例一起更新、三字短名稱撞名規則（menu bar 與實例圖示共用）；非預設實例改用 App 複本（Dock 圖示右下角標短名稱）；多開與 App 自動更新衝突（更新並重開、預設實例改用 `open -n`）；Claude 實例自動辨識登入帳號、實例刪除入口修正（列尾選單、整列右鍵、二次確認）；Antigravity 切換改寫登入 Keychain、寫入驗證與空殼憑證防線、Gemini 額度群組與 5h 時窗修正、同 email 帳號合併

## 移除 GitHub Copilot（2026-10-12 決策）

負責人判斷 Copilot 不值得維護，連同 GitHub 裝置碼登入、`gh auth token` 匯入、`copilot_internal` 額度、VS Code 實例一起移除。舊資料：`accounts.json` 與 `instances.json` 改為逐筆讀，平台解不出來的略過（`AccountStore.decode`、`StoredInstance`），GitHub 帳號在 Keychain 裡的 token 於載入時刪除；VS Code 實例的資料夾與複本留在原處不動。下文提到 VS Code 的實測（IPC socket 路徑長度、引號排除、quarantine）是當時的紀錄，規則仍適用於其他 Electron App。

## 螢幕互換（2026-10-13）

負責人在多個螢幕之間對調 AI 工具的視窗，選兩個螢幕、錄快捷鍵，按下去兩邊的視窗整批對調。歸在 AspaceI 是因為它服務的是 AI 工具的工作區，且負責人不想為此多裝一個常駐 App（Hammerspoon 等工具被否決：權限一樣大、又多一個要維護的 App）。

- 分工：`DisplaySwapManager`（組合、快捷鍵註冊、錄製、執行）→ `DisplaySwapService`（Accessibility 讀寫視窗）；座標換算在 `DisplaySwapGeometry`，純函式、有單元測試。
- 螢幕以 `CGDisplayCreateUUIDFromDisplayID` 的 UUID 存，`CGDirectDisplayID` 重新接線會換號。螢幕名稱一起存，沒接上時設定頁仍認得出是哪一台。
- 只搬「看得到」的視窗：先用 `CGWindowListCopyWindowInfo(.optionOnScreenOnly)` 拿第 0 層的視窗外框，再只留 Accessibility 視窗裡外框對得上的。單用 Accessibility 會拿到其他桌面空間與隱藏的視窗。最小化與 `AXFullScreen` 一律跳過。
- 視窗歸屬看與螢幕重疊面積最大的那一個，不看中心點。兩邊先分好再一起搬，搬過去的不會被搬回來。換算用兩個螢幕的可用範圍（扣選單列、Dock）等比縮放並收進邊界，佔滿的視窗換過去仍佔滿。
- 速度（2026-10-13 負責人反映太慢後調整）：讀取本身不慢（實測 9 個 App 合計約 0.4 秒），慢在搬動。Electron App 每改一次大小就重排一次畫面，所以呼叫越少越好：一樣大只移位置；變小先縮再移、變大先移再放（避免中途超出螢幕被拒）；長寬一增一減才用大小 → 位置 → 大小。各 App 用 `concurrentPerform` 同時讀與搬，總耗時取決於最慢的那一個。`AXEnhancedUserInterface` 開著的 App（實測 Finder）會用動畫慢慢移，搬動期間暫時關掉、搬完開回來（沿用 Rectangle 的做法）。
- 單一 App 的 Accessibility 呼叫逾時 0.3 秒，卡住的 App 不會拖住整次互換。
- 動畫（預設開，需「螢幕錄製」權限，沒權限或截圖失敗就直接搬）：macOS 不能讓別的 App 的視窗平滑移動，逐格改位置會讓每個 App 每格重排，所以用截圖做（`WindowSnapshotService` → `DisplaySwapOverlay`）。流程：規劃 → 每個螢幕截「完整畫面」與「拿掉要搬的視窗」兩張 → 蓋上與畫面相同的覆蓋層 → 截圖滑到新位置（0.32 秒）→ 底下搬真視窗 → 淡出。
  - 只截整個螢幕再切出各視窗：一個視窗一張要約 0.2 秒（7 個並行），整個螢幕一張約 0.04 秒（2026-10-13 實測）。切出的圖在重疊處會帶到前面視窗的內容，但同一螢幕的視窗搬過去相對位置不變，那一塊會被前面視窗的截圖蓋住。
  - 動畫播完才搬真視窗。同時搬時錄影看得到動畫掉格、最後一格直接跳到終點；搬動期間覆蓋層停在最終畫面。實測按下到看起來換好約 0.5 秒，到真視窗就位、淡出完約 1 秒。
  - 每個螢幕各一個覆蓋視窗（「每個螢幕有獨立桌面空間」開著時一個視窗跨不了兩個螢幕），同一張截圖放進兩個覆蓋視窗、走同一條全域座標路徑，各自只畫得出自己那一段。
  - 覆蓋視窗的圖層要自己建好再設給 view（`view.layer = root` 再 `wantsLayer = true`）。只開 `wantsLayer` 時 view 放進視窗前 `view.layer` 是 nil，圖層加不上去，覆蓋層是空的，但 CA 動畫照樣計時跑完，從回呼完全看不出問題。
  - 覆蓋視窗 `sharingType = .none`，不會被截圖或錄影錄到；要錄影驗證動畫時暫時改成 `.readOnly`。
  - 緩動用 (0.4, 0, 0.2, 1)。(0.25, 0.9, 0.3, 1) 前三格就走完八成、尾巴拖很長，看起來像卡住。
  - 截圖功能第一次用要多花約 0.2 秒啟動，App 啟動時先暖機。螢幕錄製權限允許後要重新開 App 才生效。
- 快捷鍵用 Carbon `RegisterEventHotKey`（`GlobalHotKeys.shared`，各功能一個群組）：不需輔助使用權限、App 不在前景也收得到。註冊失敗通常是被別的 App 或另一個群組先註冊走，設定頁標示。錄製（`ShortcutRecorder`）期間先撤掉全部熱鍵，否則按下已註冊的組合會被系統直接攔走、錄不進來。錄製用 `NSEvent` 本機監聽，只在 popup 開著時有效。
- 快捷鍵觸發時 popup 通常沒開，失敗（螢幕沒接、沒有權限）時同時發出提示音。
- 輔助使用授權沒有通知，子頁開著時每秒查一次。權限綁簽章，`build-app.sh` 用固定的 Apple Development 憑證簽，重新建置不會失效；改用 ad-hoc 簽章就要重新允許。

## 任務管理（2026-10-13）

選一個螢幕，左邊側欄（預設 420pt，縮圖才看得到內容、最多佔可用寬度兩成，可拖寬拖窄、可收成一條）列出所有正在跑的 Claude／Codex／Antigravity，每張卡片是即時縮圖、名稱（帳號短名，沒帳號用實例名）、額度、正在做的對話，下面接同一個螢幕的其他視窗；右邊工作區放選中的視窗。入口在設定主頁「一般」：選螢幕（只有一個螢幕時不顯示）、按開始／結束；缺權限時同一區多出允許列。2026-10-29 負責人決定拿掉快捷鍵與子頁，舊版存的 `taskModeShortcut` 在啟動時清掉。

2026-11-22：視窗被隱藏、最小化、全螢幕或在別的桌面時不再從側欄掉出去，改標「已隱藏」排在最後、縮圖停在最後一張，點了會取消隱藏並叫回來；只有視窗真的關掉（Accessibility 物件無效）或程序結束才拿掉。側欄面板加入所有桌面空間、可疊在全螢幕上、AspaceI 被隱藏時不跟著藏。

2026-12-28（負責人反映偶爾會少一個視窗，並要側欄可調寬、右邊自動填滿）：

- **側欄以正在跑的 App 為準，不以讀得到的視窗為準**（`TaskModeManager.rows`，有測試）。舊做法只列「這一刻讀得到的視窗」，用假 App 重現出五種會少一格的情況：按關閉鈕只是把視窗收起來（之後側欄沒有路可以叫回來）、開始前就隱藏或最小化、開始時 App 正忙、同一個 App 兩個視窗疊在同一個位置被認成同一個、有同大小的覆蓋層時編號認錯。沒有視窗的 App 現在留一格標「已隱藏」，忙到讀不到的標「讀取中」。
- **視窗編號直接問**（`AXWindow.windowID`，私有函式 `_AXUIElementGetWindow`，以 `dlsym` 取、取不到退回比對外框）。疊在工作區的視窗外框全都一樣，比對外框本來就分不出同一個 App 的兩個視窗。
- **叫回沒有視窗的 App 是按它的 Dock 圖示**（`TaskWindowService.reopen`）。不能用 `NSWorkspace.openApplication`：複本的 bundle id 都一樣，實測兩個都送到同一個。
- **右邊隨時填滿**（`TaskWorkspaceFit`，有測試）：不在位置上的視窗每輪調回工作區；使用者放開滑鼠馬上調，不等定時重掃。不調的有：隱藏、全螢幕、使用者拖到別的螢幕的（點側欄才叫回來）、試三次 App 都不肯照做的。取代原本「使用者自己挪了就不再動」。
- **調側欄寬度**：把手是側欄與工作區中間那條縫（`SidebarResizeHandle`），拖工作區視窗的左邊緣也算，連點兩下還原。拖曳中只有最上面的視窗跟著縮放，疊在後面的放開才一起調。寬度存 `taskModeSidebarWidth`。縮圖高度會讓，盡量不用捲；夠寬時文字移到縮圖旁邊。
- 螢幕睡眠或重新接線時先等 10 秒，回來就重新收好全部視窗，沒回來才結束；縮圖串流被系統停掉會重開（以前會永遠停在最後一張）。
- `ps` 沒跑成功時沿用上一次的執行狀態，不當成全部都關了。

2026-12-28 第二輪（負責人看過 16 項提案後挑的；沒挑的不做：做完通知、選單列數字、跳到下一個、打字搜尋、停留放大、左右並排、全部攤開、額度最多提示、記憶體、未開啟清單、自動開始、備註）：

- **對話狀態只讀本機檔案**（`TaskConversationService`，每 3 秒一次，唯讀、不連網）。三個平台都不是公開格式，App 改版後讀不懂就當成沒有資料，卡片少掉那幾行，其他照常：
  - Claude：`<實例資料夾>/claude-code-sessions/*/*/local_*.json`（標題、`turnOpenAt`、`lastTurnEdgeAt`、`lastFocusedAt`）加上 `~/.claude/sessions/<pid>.json`（所有實例共用，`hostSessionId` 對回對話）。這一輪結束但還在等背景工作時 `turnOpenAt` 是空的、`status` 仍是 busy，所以兩個都要看。停下來問問題的，看對話記錄尾端最後一次提問有沒有結果。
  - ChatGPT：`CODEX_HOME` 的 `state_N.sqlite`（清單、未讀）與 `thread_history_N.sqlite`（每一輪狀態），取版號最大的。當掉時那一輪會永遠停在進行中，所以 App 這次開啟後沒動靜的不算。分身的子對話不列。
  - Antigravity：`~/.gemini/antigravity/conversation_summaries.db` 與 `annotations/*.pbtxt`。進行中的判斷依欄位名稱寫的，查證當晚沒有正在跑的對話，未看過真的樣本。
- **輪到你**（綠點）＝做完之後使用者還沒看過。App 記的「上次看」加上任務管理自己記的：Claude 只在切過去時記一次，一直開著看的話不會再記，所以視窗在最前面、兩分鐘內有碰過滑鼠鍵盤時，開著的那個對話算看過。
- 對話列哪些：還開著的、進行中的、一天內有動靜的，最多 5 個，依建立時間固定排序（照狀態排會一直跳）。
- **點對話直接開到那個對話**：把 App 自己的連結（`claude://code/continue?session=`、`codex://threads/`）用 `NSWorkspace.open(_:withApplicationAt:)` 送給那個複本的路徑。用兩個同 bundle id 的假 App 實測，會送到指定路徑的那個，不需要自動化權限。不要用 `claude://resume`，那會匯入對話。Antigravity 沒有連結，只切視窗。還沒在真的 Claude 視窗上點過。
- **縮圖照視窗比例、不裁切**（`TaskCardMetrics`，有測試）：三種排法（縮圖在上、縮圖在左、文字全在右邊）各自算能放多大，取最大的；全部卡片一次看得到為前提，真的放不下才捲。所以每一行都是固定高度，改字級要一起改這裡的常數。
- **縮圖要關掉附屬視窗**（`includeChildWindows = false`）：預設會連提示、彈出選單那種小視窗一起截，主視窗就被縮成一半。視窗大小變了改用 `updateConfiguration`，不重開串流。
- **其他 App 的視窗**：同一個螢幕上看得到或被蓋住的一般視窗都列，只負責拉到最前面，不改位置大小、不進還原清單。AI 工具剛開、`ps` 還沒判定到的那幾秒會被當成其他 App，所以連 bundle id 一起排除。
- **⌃1 到 ⌃9**：只在任務管理開著時註冊，有幾張卡片就占幾個，依側欄由上往下。畫面上不標號碼（負責人：自己知道就好）；被別的 App 占走的記在系統日誌。
- **收成一條**：拖到 180pt 以下變 64pt，180 到 224 之間停在 224。收起來時往右拖一點就回到原寬度（`TaskModeLayout.preferredWidth`，有測試）。收起來時縮圖串流全部停掉。
- 額度剩 25% 以下黃色、10% 以下紅色，其他時候是灰的。

- 分工：`TaskModeManager`（開關、定時更新、選取、還原）→ `TaskWindowService`（掃描與搬動）；版面 `TaskModeLayout`（純函式、有測試）；側欄 `TaskSidebarView`（純展示，卡片在 `TaskSidebarCard`、收起來是 `TaskSidebarStrip`）由 `TaskSidebarHost` 接上管理器，放在 `TaskSidebarPanel`（不搶焦點的浮動面板）；縮圖 `WindowThumbnailCapturer`。
- 哪些視窗屬於 AI 工具：用 `InstanceManager.runningProcessIDs`（含預設實例）。它靠 `ps` 判定、要 0.5 到 3 秒，只在開啟時、以及有 App 開啟或結束時重抓。帳號用 `InstanceManager.currentAccount`。
- 沒選中的視窗疊在工作區後面（負責人選的，不最小化：切換是瞬間的、Dock 不會塞滿）。切換＝把視窗拉到最前並叫起它的 App。
- 切換不能一頓一頓（2026-10-13 負責人反映後修正）：(1) 點側欄後系統的疊放順序要一會兒才跟上，切 App 觸發的重掃會把選取框搶回舊視窗再跳回來，所以點的那個先鎖 1.5 秒，最上層跟上或逾時才交還（`resolveSelection`，有測試）；(2) 拉視窗走 Accessibility，App 回應慢時會等，移到背景做，側欄不凍住；(3) 觀察屬性內容沒變就不重設，縮圖每格只寫進各自的 `Thumbnail` 盒子、在獨立的 `TaskSidebarView.Preview` 裡讀，只有那張重畫，不會每秒好幾次重畫整個側欄。
- 忙碌的 App 不能掉隊（2026-10-20 負責人反映側欄有時掉隊）：App 在大量輸出時 Accessibility 會逾時，舊做法把讀不到的視窗當成不見了——從側欄掉出去、縮圖串流被關，下一輪讀到又被當成新視窗搬回工作區，結束時要還原的位置也被改記成工作區。現在視窗伺服器（`CGWindowList`，不經過 App）還列著的就沿用上一輪的（`TaskWindowScan.carryingOver`，有測試）；逾時也改成每個視窗物件各自設（讀 0.3 秒、搬動與拉到最前面 1.5 秒），不依賴它沿用 App 的設定。重掃進行中又被要求（切換 App）時排到這輪之後再跑，不丟掉。
- 每 1.5 秒重掃一次：選中的那格跟著實際最上層的 AI 視窗走，所以從別處切過去側欄也會跟上。側欄依平台與名稱固定排序，不跟疊放順序，否則每次切換整排都會跳。
- 結束時把視窗放回開始前的位置（只還原開啟期間接手、現在還在的視窗）。選的螢幕被拔掉 10 秒後自動結束。
- 任務管理開著時結束 AspaceI（選單、更新 App、登出）也先還原：`AppDelegate.beforeTerminate` 延後結束，做完才放行，最多等 5 秒，App 沒回應時不卡住登出（2026-12-25；在這之前直接結束會把視窗全部留在工作區疊著）。
- 跟著螢幕互換（2026-10-13 負責人反映互換後側欄留在原地）：側欄是 AspaceI 自己的面板，互換清單排除自己的程序，所以要另外處理。互換前 `DisplaySwapManager` 向 `TaskModeManager.swapFollow` 要兩樣東西：側欄面板（加進動畫一起滑過去）、還在工作區的視窗（直接落在新螢幕的工作區，不照比例換算，否則兩邊側欄寬度不等比會留縫或壓到側欄；使用者挪過的照一般比例）。搬完呼叫 `didSwap`：換這次開啟用的螢幕、移面板、結束時要還原的位置也照互換換算（否則一關掉視窗會回到原螢幕）。設定裡選的螢幕不改，下次開啟仍在設定的那個。
- 額度：每列一個時窗（段／週／月），剩餘百分比加重置倒數，倒數與 popup 額度表共用 `QuotaCountdown`，但側欄不寫秒（`calmText`），免得一直跳。只有倒數那幾個字包在 `TimelineView` 裡，縮圖與選取框不跟著重畫。
- 縮圖：每個視窗一條 ScreenCaptureKit 串流（每秒 3 格，寬度跟著卡片、每 60pt 一級），被蓋住的視窗也拿得到畫面。需要螢幕錄製權限，沒有就顯示平台圖示。開啟時不主動要權限：每次都跳出系統設定會打斷使用者，而且開啟流程會卡到系統設定關掉，這段期間的快捷鍵都被忽略（2026-10-13 實測）。
- Accessibility 讀寫與螢幕互換共用 `AXWindow`。

## 螢幕全黑（2026-10-27）

負責人要一鍵讓所有螢幕全黑、亮度降到最低，按滑鼠或按任意鍵就恢復；不要快捷鍵，入口只在設定 > 一般。

- 分工：`BlackoutManager`（開始、結束、事件監聽、亮度記錄）→ `BlackoutOverlay`（每個螢幕一個黑色視窗）、`DisplayBrightnessService`（亮度讀寫）。
- 視窗放在 `CGShieldingWindowLevel()`（螢幕保護程式那一層），選單列、Dock、全螢幕 App 都蓋得住；中途接上的螢幕也會補蓋、補調暗。
- 亮度走私有的 DisplayServices（`dlsym` 取函式，取不到就略過），只有內建螢幕支援；外接螢幕回傳 1000（不支援），只蓋黑不調亮度（要調得走 DDC，未做）。調暗前的亮度記在記憶體，結束時還原；只記第一次讀到的值，避免把 0 當成原本亮度。AspaceI 若在全黑期間當掉，內建螢幕會停在最低亮度，按亮度鍵即可。
- 結束條件（2026-10-29 收窄）：只認滑鼠按下（左、右、其他鍵）與一般按鍵按下。原本連滑鼠移動、捲動、修飾鍵、`systemDefined`（媒體鍵等）都算，負責人睡覺時常在沒碰任何東西的情況下被退出：這幾類在螢幕重新配置、藍牙裝置重連、系統送出硬體通知時都會出現，位移為 0 的 mouseMoved 也算數。單按修飾鍵與媒體鍵（F 列預設的亮度、音量）因此不會結束。結束時以 notice 等級記下觸發的事件類型，會留在系統日誌，事後查得到。AspaceI 在前景時用 local monitor 收並吞掉事件，不會打進底下的 App；被搶走前景時靠 global monitor（滑鼠不需權限，鍵盤要輔助使用權限）。開始後 0.6 秒內的事件不算，避免連按或按鍵重複觸發立刻結束。
- 結束時把開始前在前景的 App 叫回來；游標全黑期間隱藏。

## 設定頁結構

設定主頁只放常用項目，其餘收進子頁（`SettingsView.Page`：螢幕互換、顯示的帳號、關於；任務管理只有選螢幕與開始，直接放主頁），由 `MenuBarContentView` 切換，每個子頁各自一個捲動區；在設定分頁時再點一次「設定」回到主頁。版面元件共用 `SettingsForm`。帳號清單會隨帳號數變長，所以「顯示的帳號」移到子頁；價格表來源移到「關於」。

## 邊界

AspaceI 採本機優先架構。畫面只呈現注入的帳號及額度狀態，不直接存取登入檔案、Keychain 或遠端服務。

## 資料流

1. `CredentialImportService` 讀取既有憑證後立即交給 `KeychainService`，不輸出內容。
2. `QuotaService` 在記憶體內取得 token 並轉換各平台回應。伺服器拒絕時，畫面只顯示狀態碼，原因與 Retry-After 記在系統紀錄（category `Quota`，不含 token）。被限流（429）的帳號由 `QuotaBackoff` 逐帳號暫停：等 Retry-After 與自己的遞增間隔（10 分鐘起、每次加倍、最多 1 小時）兩者較長的，手動更新也不繞過；問成功或重新登入就歸零。只記在記憶體，重開 App 會再問一次。三個平台查額度與背景換發登入都適用；Antigravity 換發登入只有 400／401／403 才顯示憑證失效。
3. `AccountManager` 協調匯入、額度與非敏感資料保存。
4. `ExecutableLocatorService` 只做唯讀路徑探測，回傳各平台預設可執行檔位置供建立 Instance 使用。
5. `MenuBarContentView` 僅接收 `AccountManager` 與 `InstanceManager` 提供的資料；`MenuBarLabel` 只接收 `MenuBarQuotaItem` 陣列。

額度語意統一為「剩餘百分比 + 時窗種類」。時窗只認三種，標籤統一：5h = 段（S）、7d = 週（W）、1m = 月（M）；其他長度的時窗在解析階段就丟棄，不顯示。標籤走 `Resources/Localization` 的 `Localizable.strings`（zh-Hant 為預設，en 為 S／W／M）。

| 平台 | 端點 | 時窗 |
| :--- | :--- | :--- |
| Codex | `chatgpt.com/backend-api/wham/usage` | `primary_window`／`secondary_window` 依 `limit_window_seconds` 判定；Pro 等方案可能只有 7d |
| Claude | `api.anthropic.com/api/oauth/usage` | `five_hour`、`seven_day` |
| Antigravity | `<host>/v1internal:retrieveUserQuotaSummary`，必要時加問 `retrieveUserQuota`；host 見下 | 這一欄一律是 Gemini 的額度（2026-09 起的決定，Claude／GPT 群組即使週額度 0% 也不看）。來源依序：摘要的 Gemini 群組（5h／7d）→ 摘要沒有 Gemini 群組時，`retrieveUserQuota` 逐模型 `gemini-*` 的 `remainingFraction`（取最小）→ 兩者都沒有 Gemini 才用 Claude/GPT 群組（`3p-*`）；都沒有就整筆丟棄，不退回第一個群組。2026-12-02 起 huangyouci0509（Pro）的摘要只剩 `3p-*` 一組，官方 IDE 的額度頁也只列這組，Gemini 只在模型選單顯示逐模型比例；同一天另一個 Pro 帳號仍有 Gemini 群組。12-02 的修正曾改成退回 `3p-*`，結果這個帳號那晚用 Gemini 用掉 26% 卻顯示 100%／100%，12-03 改成上面的順序。逐模型比例沒有標時窗：12-03 實測 Gemini 各模型同一個比例，重置時間正好是那一段第一次使用（對話紀錄 22:18:51 恢復活動）加 5 小時，沒用過的模型則回「現在 + 5 小時」，所以重置在 5 小時 10 分內算段、更遠算週，沒有重置時間時算段。週限額用完時 5h 桶會回週的重置時間與被壓住的比例，此時視為 5h 未使用：顯示 100% 且不顯示倒數。判定沿用 cockpit-tools `getAntigravityQuotaDisplayItems`，但多要求 5h 的重置時間不早於週的——沒用過的 5h 視窗本來就回「現在 + 5 小時」，單看「距今超過五小時」會在邊界誤判而抹掉還在走的倒數（2026-09-18 實測：5h 重置 5.08 小時後、週重置 6.2 小時後，兩個都還沒被壓住） |

#### Antigravity 的後端有兩個

`cloudcode-pa.googleapis.com`（prod）只服務 GCP ToS 帳號；其餘（含所有消費者方案）的使用量記在
`daily-cloudcode-pa.googleapis.com`。**問錯後端不會報錯**，只會回一份沒有任何使用紀錄的額度：
所有桶都是 100%，`resetTime` 是「現在 + 視窗長度」。2026-09-18 實測同一個 token 同時打兩個 host，
prod 回 100%／100%，daily 回 87%／21%，後者才和官方 App 畫面一致。

判定沿用 cockpit-tools 的 `resolve_cloud_code_base_url` 與 `create_oauth_info_with_metadata`：
`standard-tier` 走 prod，其餘走 daily；`@gmail.com`／`@googlemail.com` 一律走 daily，即使 tier 對得上。
tier id 存在 `Account.tierID`，每輪從 `loadCodeAssist` 更新——它同時決定後端與方案，而帳號第一次
出現時手上還沒有 tier，所以預設值必須是 daily。`loadCodeAssist` 也要打同一個 host。

額度每五分鐘在背景更新；失敗時保留最後一次成功快取並於帳號列顯示狀態。同一時間只跑一輪（期間再被呼叫就排到下一輪），避免兩輪同時換發輪替式 refresh token。

### Token 保活

- 本機匯入的帳號：每輪先從官方客戶端的檔案重新讀取憑證（只讀檔案），內容變了才寫回 Keychain；由官方客戶端負責換新。寫回前先確認檔案屬於該帳號（`AccountManager.localFile`）：能從 id_token 取得身分就比對身分，取不到就比對 refresh token（Google 的不輪替），兩者都判斷不出來時只信任 `origin == .local` 的帳號。少了這道判斷，使用者在官方 App 裡換回別的帳號後，AspaceI 會把官方 App 的憑證蓋到切換進來的帳號上，畫面看起來就像「切換沒有生效」。
- 實例登入著的帳號：只用實例的 token，AspaceI 不換新（見下方「實例登入自動偵測」）。
- 其餘 AspaceI 自己登入或從檔案匯入的帳號：Claude 在 `expiresAt` 前一分鐘換新；Codex 在 `last_refresh` 超過 7 天（或沒有紀錄）時換新；兩者遇到 401/403 也會換新重試。Antigravity 每次都用 refresh token 換 access token。
- 只在 App 執行時運作，需要常駐請開「登入時開啟」。

### 方案

| 平台 | 來源 |
| :--- | :--- |
| Codex | usage 回應的 `plan_type`；`prolite` 為 Pro 5x，`promax` 或單純 `pro` 視為 Pro 20x（沿用 cockpit-tools 判定，API 目前不區分） |
| Claude | `api/oauth/profile` 的 `organization.rate_limit_tier`（Max 5x/20x）或 `organization_type` |
| Antigravity | `loadCodeAssist` 的 `paidTier.id`，沒有才看 `currentTier.id` |

Claude 與 Antigravity 的方案需要額外請求，只在帳號還沒有方案時查一次。額度表以灰色膠囊顯示方案；目前帳號以粗體呈現，其餘帳號為次要色。

## App 生命週期與介面

- App 採 accessory activation policy，不顯示 Dock 圖示。
- App 只有 menu bar popup，不建立一般主視窗或漂浮視窗。
- Popup 分為額度、用量、實例、設定四個分頁（用量的資料流與規則見 `dev-only/usage-stats/overview.md`）；帳號管理併入額度分頁，以單列卡片呈現並由列尾選單切換帳號。
- Popup 固定 456 × 640，每一頁各自一個捲動區（切頁從頂端開始）。捲動區貼齊 popup 四邊，14pt 留白放在捲動內容裡，邊緣也捲得到；分頁列與錯誤訊息以 `popupBar`（`safeAreaBar`）固定在上下緣，內容捲進列底下時由系統柔和邊緣模糊淡出。2026-10-12 實測：SwiftUI `Material` 與 `NSVisualEffectView(.withinWindow)` 都模糊不到捲動內容，只會疊一層白，所以不自己畫；macOS 26 以前沒有柔和邊緣，退回捲動區接在列的邊界。曾嘗試高度隨內容並錨定左上角，但 MenuBarExtra 視窗縮放時仍會跳動，因此改為固定尺寸（2026-09-13 決策）。加入帳號與新增實例在 popup 內切換畫面，不使用 sheet。
- 字級：macOS 不支援 Dynamic Type，popup 內一律使用 `Font.scaled(_:)`，以系統文字樣式基準放大 1.2 倍；根視圖設定 `.scaled(.body)` 讓控制項文字一併放大。
- MenuBarExtra 視窗不吃 `preferredColorScheme`，以 `PopupWindowConfigurator` 直接設定 NSWindow 為 aqua。
- Menu bar 顯示使用者在設定勾選的帳號（不設上限，越多越長），格式為「平台單色標誌 短名稱 百分比」，以 `|` 分隔；百分比依設定的額度類型（`MenuBarQuotaMode`：段、週、月、段+週、最少，預設段+週）取時窗，帳號沒有所選的任何時窗時（例如 Codex 免費方案只有月）退回剩餘最少的那格，沒有額度顯示 `--`；多段內容以 `ImageRenderer` 畫成單張 template 圖交給系統上色。未勾選時只顯示 App 單色圖示。帳號名稱取 email／login 的使用者名稱。
- 短名稱（`ShortLabel`，menu bar 與實例 Dock 圖示共用）：取前三字；任兩個前三字相同時保留前兩字、第三字改取各自第一個不同的字（三個以上就先分出獨一的，同組的再往後比；比到某個名稱結束時它保留原本前三字）；比到最後仍相同就第三位改用 1、2、3…（依帳號順序）。比較範圍是**所有帳號**而非只有勾選的，同一個帳號在 menu bar 與 Dock 才會是同一個短名稱。
- App Icon 原始檔為 `Support/AppIcon.icon`（Icon Composer 格式），`build-app.sh` 以 `actool` 編譯為 `Assets.car` 與 `AppIcon.icns`；menu bar 圖示與平台單色標誌為 `Resources/Logos/*-glyph.png`。
- 額度頁（`QuotaTableView`）每個平台一張卡片，卡片標題列同時是欄名（段／週／月），三欄在所有卡片對齊以便比較；沒有該時窗顯示「–」。只顯示百分比，不用顏色區分高低。底部顯示最近一次更新時間。
- 有百分比的格子在下方顯示該時窗的重置倒數（`QuotaCountdown`）：最多兩個時間單位，第二個單位為零時只顯示一個，已重置則不顯示。整張表包在 `TimelineView(.periodic(from:by:))` 的每秒節拍裡重畫，popup 收起後視圖消失就不再更新。
- popup 內的二次確認一律用 `ConfirmationOverlay` 蓋在畫面上，不用 `confirmationDialog`／`alert`：MenuBarExtra 的面板不會成為 key window，系統對話框畫得出來但收不到點擊。確認請求由畫面外部注入（`ConfirmationRequest`），統一由 `MenuBarContentView` 呈現。
- 卡片一律使用 `cardStyle()`：白底、連續圓角、極淡陰影，不畫外框。
- 平台彩色圖示取用 `Sources/AspaceI/Resources/Logos/` 內的官方標誌，經 `Bundle.module` 載入；`scripts/build-app.sh` 必須將 SwiftPM resource bundle 一併複製進 `.app`。
- 使用者只能從 popup 的「結束 AspaceI」真正終止 App。
- 登入時開啟採用系統 `SMAppService.mainApp`，不自行維護 LaunchAgent。

## 加入帳號

登入流程狀態由 `AccountLoginManager` 持有（在 `@main` 建立並注入），不能放在畫面裡：使用者切到瀏覽器時 popup 會收起、畫面消失，若流程跟著畫面走，loopback 回呼會被取消、Claude 貼授權碼時也找不到原本的 PKCE。popup 再打開時，若流程還在進行或失敗會自動回到加入帳號畫面；在背景完成則直接關閉流程。

加入帳號畫面上方選平台（四個圖示卡片），下方三張方式卡片：瀏覽器登入、讀取這台 Mac（顯示該平台官方檔案路徑與是否找到，只讀該平台）、貼上或拖入（文字框接受貼上、拖入檔案或選擇檔案）。貼上內容由 `CredentialDetector` 依形狀判斷是哪個平台的憑證或帳號備份檔，辨識到的平台優先於上方選擇；辨識不出來才用所選平台。流程狀態由 `AccountLoginFeature` 持有，網路與格式轉換在 `OAuthService`。

| 平台 | 流程 | 回呼 |
| :--- | :--- | :--- |
| Codex | PKCE authorization code | `OAuthCallbackServer` 聽 `localhost:1455/auth/callback`（官方註冊的固定埠，官方客戶端登入中會衝突） |
| Antigravity | PKCE + client secret，`access_type=offline` | `localhost:51121/oauth-callback` |
| Claude | PKCE，官方手動回呼頁 | 使用者把頁面上的 `code#state` 貼回 App |

OAuth 取得的憑證寫成各官方客戶端的原生格式（Codex `auth.json`、Claude Code `.credentials.json`、Antigravity `jetski-standalone-oauth-token`），因此可直接投影到實例或官方客戶端。Antigravity 另外保留回應中的 `id_token`，它同時是官方檔案的登入身分與 AspaceI 判斷憑證屬於誰的依據。同平台同 email 的帳號視為同一人，重新登入時覆寫憑證；本機匯入的帳號也算在內，合併時保留 `origin == .local`（換新仍由官方客戶端負責）。先前排除 `.local` 會讓同一個 Google 帳號變成兩列、額度數字一模一樣，互相切換看起來沒作用。

### Token 輪替

Codex 與 Claude 的 refresh token 會輪替。只有 `origin` 不是 `.local`、而且沒有實例登入著的帳號，才會在額度請求回 401/403（Claude 另在 `expiresAt` 前一分鐘）時換發並寫回 Keychain；本機匯入的憑證屬於官方客戶端，AspaceI 換發會讓官方客戶端被登出。

### 實例登入自動偵測（2026-11-06）

**為什麼**：Claude 帳號常出現「授權碼無效或已過期」，重登一個又換另一個壞。查證（2026-11-06）：AspaceI 自己的換發鏈是連續的——claude-max-1 前一晚換發成功、05:21 還查得到、05:26 到期換發被伺服器回 400，中間 AspaceI 沒碰過那把 refresh token；同時段其他帳號每 8 小時換發都成功。每個 Claude 帳號都登入在一個桌面 App 實例，而桌面 App 的 Code 分頁用跟 AspaceI 同一個 Claude Code client ID（`9d1c250a…`）替同帳號拿 token。外部回報（anthropics/claude-code issue 80292）同帳號另一處登入後，這邊的 refresh token 會在幾小時後換發時才失效。Anthropic 未正式說明，屬推論；但只要 AspaceI 不自己持有這種帳號的登入，就不會再踩到。

**做法**：每輪額度更新開頭（`AccountManager.syncInstanceAccounts`），從 `InstanceManager.credentialSources()` 取得各實例資料夾，在背景執行緒由 `InstanceAccountDetector` 讀出各實例登入的帳號：

- Claude（預設與所有實例）：`config.json` 的 `lastKnownAccountUuid` 決定是誰；`oauth:tokenCacheV2`／`oauth:tokenCache` 是 Electron safeStorage 加密（base64(`v10` + AES-128-CBC)，IV 16 個空白，鑰匙 = PBKDF2-SHA1(鑰匙圈 `Claude Safe Storage`／`Claude Key`, `saltysalt`, 1003, 16)）。所有複本的 App 名稱都是 Claude，共用同一把鑰匙，第一次讀時跳一次授權視窗（要按「永遠允許」；App 以 Apple Development 憑證簽章，重建後不必重按）。被拒時不自動重問（否則每五分鐘跳一次），按額度分頁的更新鈕才再問：2026-11-06 實測電腦閒置約 10 分鐘時，securityd 顯示視窗後 2 毫秒就判為未允許，使用者根本沒看到。挑同帳號、scope 含 `user:profile`、還沒過期的 token 中最晚到期的一筆（`ClaudeDesktopCredentialService.selectToken`）。**只用 access token**，快取裡的 refresh token 絕不使用，換新交給桌面 App。2026-11-06 實測：claude-max-1 在 AspaceI 的登入已失效時，實例快取的 token 查 `api/oauth/usage`、`api/oauth/profile` 都回 200；只有 `user:inference` 的那幾筆回 403。
- Codex（非預設實例）：實例的 `CODEX_HOME/auth.json`，以 id_token 的 email 辨識。預設實例（`~/.codex`）仍走本機匯入。實例換新後，把最新的 auth.json 寫回 Keychain 裡的副本；實例啟動時資料夾裡已經是綁定帳號的登入就不覆寫（`InstanceManager.needsProjection`），否則會拿 AspaceI 手上較舊的副本蓋掉實例換新過的 token。
- Antigravity：不偵測。2.0 起登入在系統鑰匙圈的同一個位置，整台 Mac 只有一份，由本機匯入處理；Google 的 refresh token 不輪替，AspaceI 自己保管也不會互搶。

對應規則（`AccountManager.reconcileInstanceAccounts`，有測試）：Claude 以 `accountUUID`、Codex 以 email（不分大小寫）對到既有帳號；對到就改用實例的登入查額度（不改 `origin`，實例登出後退回 Keychain 裡那份），對不到就新增 `origin == .instance` 的帳號（不存憑證）。使用者移除過的偵測帳號記在 UserDefaults `dismissedInstanceAccounts`，按「讀取這台 Mac」才清掉。實例有登入但 token 過期時顯示「實例登入已過期」、`.instance` 帳號的實例登出時顯示「實例未登入」，兩種都不退回 AspaceI 自己換新。實例換了登入帳號（`signedInAccountUUIDs` 變動）時立刻跑一輪。

桌面 App 的 `plan-usage-history.json` 只在開過它的額度面板 24 小時內更新，不能當資料來源。

### 匯入／匯出

設定頁「帳號備份」匯出全部帳號為 `aspacei.accounts` v1 JSON（含完整憑證，檔案權限 0600，匯出前確認）。匯入同時接受此格式與其他工具（例如 cockpit-tools）的帳號陣列，依欄位形狀判斷平台：`tokens` → Codex、`claudeAiOauth` → Claude、`refresh_token` → Antigravity。加入帳號畫面的「匯入檔案」先嘗試帳號檔，失敗再當成所選平台的單一憑證。

## 機密資料

- Token 與 refresh token 只存入 macOS Keychain，而且集中成單一項目（service `com.huangyouci.AspaceI`、account `credentials-vault`，內容為 reference → 憑證的 JSON），啟動後讀一次並快取在記憶體。macOS 對每個項目各自要求授權，分散存放時帳號越多跳越多次。舊版每帳號一個項目的資料在第一次讀到時併入並刪除。
- `build-app.sh` 優先使用本機的 Apple Development／Developer ID 簽章。Keychain 依簽章判斷是否為同一個 App；ad-hoc 簽章每次建置都會變，導致「永遠允許」失效而反覆詢問。
- 啟動時的自動匯入只讀檔案（`~/.codex/auth.json`、`~/.claude/.credentials.json`），不讀其他 App 的 Keychain 項目；那些只在使用者按「本機偵測」時讀取。Antigravity 的 `gemini`／`antigravity` 項目是例外，它就是官方 App 現行的登入位置，而且讀取不跳授權視窗，等同於讀檔案。
- 一般 JSON 僅保存帳號識別資訊、平台、方案、額度快取及重置時間。
- Log 不得包含 token、Authorization header、Cookie 或原始登入檔案內容。

## 多 Instance

實例一律是桌面 App，依服務分組：Antigravity、Claude、Codex。App 由 `ExecutableLocatorService` 在 `/Applications` 與 `~/Applications` 尋找；未安裝時整組停用。

- 每組第一個是「預設」實例：不存檔、不可刪除，id 依平台固定。以 `open -n -a` 開啟系統原本的 App 設定。`-n` 不能省：同一個 App 已有其他實例在跑時，沒有 `-n` 的 `open` 只會把其中一個（不一定是哪個）叫到前面，預設實例根本沒開（2026-10-09 使用者回報「再開啟不一定是我要的 Instance」）。啟動只在實例沒有執行時發生；萬一狀態過期多開了一個，Electron 的單一實例鎖會讓它把焦點交給原本那個後自行結束。
- 其他實例以 `open -n -a <複本> --args --user-data-dir=<資料夾>` 開新程序（2026-09-14 四平台實測；複本見下方「非預設實例的 App 名稱與圖示」）：
  - 必須用等號形式；Claude 會忽略空格分開的寫法，改用預設資料夾。
  - Codex（ChatGPT.app）另以 `--env CODEX_HOME=<資料夾>`、`--env CODEX_ELECTRON_USER_DATA_PATH=<資料夾>/app-data`；新版只認這個環境變數，沒設的話第二個程序會被單一實例鎖直接結束。
  - Claude 正式版會刪掉 `CLAUDE_USER_DATA_DIR`，不再傳。
  - 實例資料夾名稱取 UUID 前 8 碼：VS Code 在資料夾內建立 IPC socket，完整 UUID 會超過 macOS 104 字元的 socket 路徑上限而啟動即結束。舊實例沿用已存的路徑。
  - `open` 會把呼叫端的環境變數轉交給 App，啟動時濾掉 `DYLD_*`。
- `ps` 一律在背景執行（`InstanceManager.processList`），`refreshRunning`／`refreshCloneIcons` 為 async：程序多的機器上 `ps -axww` 要 0.5 到 3.5 秒（2026-10-12 實測 4800 個程序），原本在主執行緒同步跑，切到實例分頁整個 popup 會卡住。同一時間只跑一輪，期間再被呼叫就排到這輪之後；啟動時先抓一輪，第一次打開實例分頁狀態就是對的。
- 執行狀態以 `ps` 比對主執行檔：`.app/Contents/MacOS/` 之前的路徑不能再有 `/Contents/`（排除 Frameworks 裡的 Helper）也不能有引號（排除 VS Code 讀 shell 環境的 `/bin/zsh -c '…/Code'`）。預設實例是原本 App 名稱（只比對名稱，因為隔離中的 App 會從 AppTranslocation 暫存路徑執行）、沒有 `--user-data-dir`、不在複本資料夾的那個；其他實例不看 App 名稱（複本檔名會變），只比對資料夾（等號與空格兩種寫法都認）。停止送 SIGTERM。
- 帳號綁定只在 AspaceI 能把憑證放到 App 讀得到的位置時提供：Codex（預設與獨立實例，寫入 `auth.json`）、Antigravity 預設實例（寫入官方 token 檔）。Claude Desktop 的登入存在加密的儲存區，不提供綁定，實例內自行登入一次；登入後 AspaceI 會自動偵測並用它查額度（見「實例登入自動偵測」）。
- Claude 實例（含預設）改為**自動辨識**目前登入的帳號，列上只顯示、不提供選單：讀該實例資料夾 `config.json` 的 `lastKnownAccountUuid`，同時要有非空的 `oauth:tokenCache*` 才算登入中（`lastKnown` 登出後可能殘留，這一點未實測登出行為），再對到 `Account.accountUUID`（Claude `api/oauth/profile` 的 `account.uuid`，帳號沒有時每輪補抓）。2026-10-08 實測兩者同一套編號：`~/.claude.json` 的 `oauthAccount.accountUuid` 與預設 Claude 相同，兩個實例都對到正確帳號。不能做成像 Codex 的選單：AspaceI 手上是 Claude Code 的 OAuth token，桌面 App 的登入是 claude.ai cookie 與 safeStorage 加密的 token 快取，寫不進去。登入狀態在打開實例分頁與按更新時重讀。
- Claude 實例（含預設）不放自己的 menu bar 圖示：每個實例各放一個，多開時擠滿 menu bar。啟動前把該實例 `claude_desktop_config.json` 的 `preferences.menuBarEnabled` 設為 false（Claude 設定頁的同一個開關，關掉時 App 不建立 `Tray`），其他欄位原樣保留，格式不對就不寫、照常啟動。只能在實例沒執行時寫：Claude 啟動時把設定讀進記憶體，之後以記憶體的版本整份寫回，執行中改檔案會被蓋掉。所以已在執行的實例要經 AspaceI 重開一次才生效；預設實例被 ShipIt 或 Dock 直接打開時沿用檔案裡已寫入的值。2026-10-10 實測：AspaceI 開啟的測試實例沒有 status item，Claude 啟動與結束寫回後值仍為 false。
- `instances.json` 為 `{instances, defaultAccountIDs}`，仍可讀舊版只有陣列的格式。

### 多開與 App 自動更新

Claude（Squirrel／ShipIt）、VS Code（Squirrel）、Codex（Sparkle）的更新程式都要等**同一個 App 的所有程序**結束才換掉 App。多開時這個條件永遠不成立，造成：

- Claude 下載好更新、閒置一段時間後會自己結束來安裝（記錄檔 `[stealth-update]`／`beforeQuitForUpdate`），但 ShipIt 等不到其他實例結束，**安裝不會發生、結束的那個實例也不會被重新打開**——使用者看到的是「多開被關閉」。2026-10-09 實測：12:25 關掉 2-big、12:30 關掉預設實例，1-big 一直開著，ShipIt 從 05:19 起每次都停在 `Detected this as an install request`，`main.log` 每次啟動都報 `Previous update install did not apply`。所有實例共用 `~/Library/Logs/Claude/main.log`，要以記錄中的 user-data-dir 或 session 檔所在資料夾判斷是哪個實例。
- 等到使用者把全部關掉，ShipIt 才安裝，`launchAfterInstallation` 為真時只會開 `/Applications/Claude.app`（不帶參數 = 預設實例）。
- Codex 的 Sparkle `Autoupdate` 也是同樣情形（當天 16:22 起一直在等）。

非預設實例改用各自的複本後，更新程式不再互相卡住（Squirrel 只等同一路徑的程序），但每一份各自更新、版本會分岔。**同平台的實例要一起更新**：

- 複本的來源是「原本的 App 與同平台所有複本中版本最新的那份」（同版用原本的 App），哪一份先拿到更新，其他複本下次開啟就跟上。原本的 App 只有它自己的更新程式能換（AspaceI 不寫 `/Applications`），所以複本較新時預設實例會晚一步。
- `refreshRunning` 判斷該組要不要更新：原本 App 或該平台任一實例複本的 `Squirrel.framework/Resources/ShipIt`、`Sparkle.framework/…/Autoupdate` 在跑，或有執行中的實例（以主程序命令列取出它的 App 路徑讀版本）比最新版舊。成立時該組標題顯示「更新並重開」。
- 確認後關閉該組**所有**執行中實例、等主程序結束（10 秒）、等上述更新程式全部結束（60 秒），再把原本開著的開回來（複本此時換成最新版）；更新逾時也照樣開回來。App 自己先結束的那個實例不在清單裡，要手動開。
- 不自動關閉執行中的實例：關掉會中斷進行中的工作，AspaceI 看不出 App 是否閒置。
- Sparkle 是否也只等同一路徑未驗證。

### 非預設實例的 App 名稱與圖示

Dock 顯示的是程序所屬 bundle 的圖示，執行中無法從外部改（2026-10-09 實測）：`_LSSetApplicationInformationItem` 對別的程序設顯示名稱回傳 0 但不生效；Claude 的 Electron fuses 關掉了 `RunAsNode`、`NODE_OPTIONS`、`--inspect` 且啟用 asar 完整性檢查，無法注入；Dock 標記只在 App 內部設定；`disableAutoUpdates` 是依 bundle id 套用到所有 Claude 的企業政策。

因此每個非預設實例啟動前由 `AppCloneService` 準備一份**複本**，四個平台都一樣：

- 位置：`Application Support/AspaceI/Apps.noindex/<實例 id 前 8 碼小寫>/<App 名稱> - <使用者名稱>.app`。`.noindex` 讓 Spotlight 不收錄——從 Spotlight 直接打開複本會開到預設資料夾。
- `clonefile` 整包複製（APFS，不到 1 秒、幾乎不佔空間），不動 `Contents`、不重簽；簽章與 bundle id 不變，`codesign --verify` 與原 designated requirement 都通過，Keychain 不再詢問、TCC 權限沿用。只在 bundle 根目錄以 `NSWorkspace.setIcon` 寫 `Icon\r`（`--strict` 會因此失敗，一般驗證不受影響）。
- 圖示：原本 App 的圖示（不是複本的，複本已帶標籤）右下角疊深色膠囊與三字短名稱（`InstanceIconRenderer`、`ShortLabel`）。帳號：Claude 取實例 `config.json` 辨識到的帳號，Codex 取綁定的帳號，短名稱與 menu bar 相同；不知道帳號時用實例名稱，與所有帳號及其他這類實例一起比。圖示上的字記在複本資料夾的 `badge` 檔（bundle 外）；帳號變了，下次啟動就重新複製一份。短名稱的撞名規則看所有帳號，任一帳號增刪改名或實例增刪、綁定、Claude 登入帳號變動時（`AspaceIApp` 的 `onChange`），`InstanceManager.refreshCloneIcons` 立刻對**沒在執行、已有複本**的實例重跑 `prepare`（字沒變就只沿用），避免 Dock 上兩個實例同字；執行中的改不了，下次啟動時重做；平台有更新程式在跑就整組跳過。不做定時刷新：圖示只會因為上述事件改變。
- 原本 App 帶 `com.apple.quarantine` 時（實測 VS Code 有）複本會移除它：原版已經過使用者確認，複本換了位置會被再問一次或改從暫存路徑執行。
- **開過的複本不能改**（2026-10-10 實測）：macOS 的「App 管理」保護在 App 開過一次之後生效，沒有該權限的 App（AspaceI）寫不進 bundle 裡任何東西——`setIcon` 回傳 false、建檔失敗；但整包改名、搬移、刪除都可以，剛複製還沒開過的也可以寫。ShipIt 是同一個開發者簽的，不受限。早期每次啟動都在原地重畫圖示，所以複本只有第一次開有圖示，之後一律「無法設定實例圖示」並退回用原本的 App 開——Dock 沒圖示，還讓原本 App 的 ShipIt 等不到程序結束，預設實例自我更新時關掉就回不來（2026-10-10 01:00 那次晚了 34 分鐘）。
- 沿用或重做（`AppCloneService.plan`）：實例資料夾內版本最新、不比來源舊、`Icon\r` 還在、`badge` 與這次相同的複本才沿用（只改檔名；ShipIt 可能把檔名改回 `Claude.app`）。否則從版本最新的那份（可能就是這份複本自己，保留它較新的版本）`clonefile` 到 `.staging.app`、在暫存那份畫圖示，再刪掉舊的、改名到位。版本直接讀 Info.plist，`Bundle(url:)` 依路徑快取會回舊值。
- 名稱：Dock 滑鼠移上去的標籤是複本的**檔名**（`Claude - <使用者名稱>`），2026-10-09 使用者實際確認。`NSRunningApplication.localizedName`／`lsappinfo` 回報的仍是 `CFBundleName`（`Claude`），不能拿來判斷 Dock 顯示什麼；App 自己的選單列名稱也仍是 `Claude`。
- `claude://` 的預設處理者仍是 `/Applications/Claude.app`，複本只是候選。
- 複本更新：ShipIt 安裝完重開時不帶參數，開到預設資料夾。`InstanceManager.startMonitoring` 監看 `didLaunchApplicationNotification`，在複本資料夾內、命令列沒有 `--user-data-dir` 的程序一律關掉，改以實例資料夾重開（ShipIt 整包換掉後 `Icon\r` 不見，這時會重新複製並畫回圖示）。實例已經在跑（例如從 Dock 點了複本）就改為把它叫到前面，否則使用者看到的是點了之後開一下就關掉。AspaceI 沒在執行時這段不會發生。
- `ShipItState.plist` 在 `~/Library/Caches/com.anthropic.claudefordesktop.ShipIt/`，同 bundle id 共用：複本下載更新時會把狀態改成指向自己，蓋掉原本 App 排好的安裝；原本 App 下次檢查更新（約 20 分鐘到 1 小時）會重新排。帶 `Icon\r` 的複本可被 ShipIt 成功更新（2026-10-10 05:45 實測，更新後 `Icon\r` 消失）；任何一份更新後其他複本都會從它重做。
- **有程序在跑就不換掉複本**（2026-10-20 負責人反映 Dock 上的實例圖示會消失、點不開、像史萊姆一樣多出一格）：實測 claude-max-3 的 ShipIt 放棄更新後不帶參數把複本開起來（開到預設資料夾），`recoverBareClone` 送了 SIGTERM 但它沒結束，10 秒後照樣重開實例、重做複本，把它的 bundle 刪掉換新。它就此成了 LaunchServices 認不得（bundle id、執行檔都是 NULL）、結束不掉、Dock 上沒有圖示又點不開的另一格，跑了一天多。現在：(1) 複本資料夾裡有任何程序（`NSWorkspace.runningApplications` 的 bundle 路徑，含 Helper；不用 `ps`，這裡在主執行緒上）時 `prepare` 原樣沿用（`PreparePlan.keepAsIs`，有測試），`refreshCloneIcons` 也跳過；(2) 不帶參數的程序 10 秒內沒結束就 SIGKILL——它剛開不久、開的是預設資料夾，沒有使用者在用的東西。
- 刪除實例時一併刪除複本資料夾（可重建的衍生資料，不進垃圾桶）。

2026-10-09 實測：以正式程式碼建立 Claude 與 VS Code 複本，用測試資料夾開啟後 Dock 顯示帶字樣的圖示，簽章驗證通過、沒有跳鑰匙圈詢問。

刪除 Instance 時先送 SIGTERM 並等主程序結束（最多 10 秒，逾時則不刪），否則還在跑的 App 會把資料夾寫回來。只允許處理 `Application Support/AspaceI/Instances/` 的直接子目錄，並移至垃圾桶以保留復原能力；外部路徑一律拒絕。

刪除入口是列尾 ⋮ 選單與整列右鍵，經 `ConfirmationOverlay` 確認。早期只掛 `.contextMenu` 而列上沒有 `contentShape`，名稱與按鈕之間的空白收不到右鍵，使用者回報「實例刪不掉」（2026-10-08）；當時實測 Claude／Codex 實例 SIGTERM 0.3 秒內結束、移到垃圾桶與寫回 `instances.json` 都正常，問題只在入口。Codex 實例關閉後 crashpad 與 git 子程序會殘留幾秒，資料夾已在垃圾桶，不影響刪除。

### 切換帳號

「切換」＝把預設實例（官方 App）換成這個帳號，目前只支援 Codex（寫 `~/.codex/auth.json`，需要完整 tokens）與 Antigravity（寫 `~/.gemini/jetski-standalone-oauth-token`）。

Antigravity 的登入位置隨版本改變，`< 2.0` 在 `state.vscdb`，**`>= 2.0` 在 macOS 登入 Keychain**（service `gemini`、account `antigravity`，內容為 go-keyring 的 `go-keyring-base64:<base64(JSON)>`）。`~/.gemini/jetski-standalone-oauth-token` 只是附帶產物，官方 App 不從那裡讀登入身分。2026-09-18 實測這台 Mac：Antigravity.app 2.14.0，Keychain 內是 A 帳號、jetski 檔案內是 B 帳號，兩者長期不同步——先前只寫檔案的版本切換一律不生效，額度顯示的也是官方 App 已經不在用的那個帳號。判定與封裝形狀比對自 cockpit-tools `antigravity_credential.rs` 與 `commands/account.rs`（`>= 2.0.0` 走 SystemCredential，版本解析不出來時也走這條）。

`AntigravitySystemCredentialService` 負責這個項目。**讀取只在使用者主動按「讀取這台 Mac」時進行**：AspaceI 自己寫入時用的是「允許所有程式」，但官方 App 每次自己換 token 都會把項目重寫成只信任它自己，背景輪詢去讀就會每五分鐘跳一次 Keychain 密碼框（2026-09-18 實際踩到）。背景路徑完全不呼叫，退回 jetski 檔案——它可能停在舊帳號，那是可以接受的代價。cockpit-tools 在 macOS 上根本不讀這個項目（`read_antigravity_system_credential` 只編進 Windows），推測是同一個原因。`load(allowPrompt:)` 在 false 時另外帶 `kSecUseAuthenticationUISkip` 當第二層保險，但不靠它決定要不要讀。

寫必須走 `/usr/bin/security add-generic-password -A`，先刪再加。以 `SecItemAdd` 建立的項目只有 AspaceI 自己能讀，官方 App 會被 Keychain 拒絕而當成沒登入。憑證只能放在 `-w` 的參數值裡：`-w` 不帶值改由 stdin 讀時，`security` 會在 **128 個字元處無聲截斷**（2026-09-18 實測送 418 字元讀回 128），寫出半截 JSON 把官方 App 的登入弄壞。代價是憑證短暫出現在行程參數列，與 cockpit-tools 相同。

寫入有三道防線，缺一不可——這個項目是官方 App 唯一的登入來源，寫壞就是把使用者登出：

1. **寫出去的憑證必須可用**：`isUsableAntigravityToken` 要求 access token 非空且 expiry 不是 1970 預設值。只有 refresh token 的憑證一律擋下讓切換失敗，不寫半份出去。
2. **寫完讀回逐位元組比對**：Keychain 寫入不回報長度，不驗就會把截斷當成切換成功。
3. **失敗還原**：寫入前留住原項目，狀態碼非零或比對不符就放回去。

`CredentialProjectionService.projectToDefaultClient` 的 `writeSystemCredential` 必須可抽換。這個目的地是系統層級的，不隨 `homeDirectory` 改變：2026-09-18 有一次 `swift test` 用預設寫入器把測試用的 `{"refresh_token":"1//r"}` 寫進了開發機上 Antigravity 正在用的登入，測試自己的臨時 home 完全擋不住。凡是寫到 `homeDirectory` 以外的服務，測試都要注入假的寫入器。

jetski 檔案仍然同步寫一份給 Gemini CLI 與舊版用，寫失敗不影響結果。

切換前一定先用 refresh token 換一份可用的 access token（`OAuthService.refreshAntigravity`），連同 `id_token` 與未來的 `expiry` 一起寫進去，換發結果同時寫回 AspaceI 的 Keychain 並把 id_token 裡的 email 補進帳號。只寫 refresh token、access token 留空、expiry 給 1970 的內容不算切換成功：官方 App（Electron）自己保有 Google 登入 session，拿到不能用的憑證會靜默回到原本的帳號。換不到新 token 且手上的 access token 也過期時，直接把換發失敗的原因丟出去讓切換失敗，不寫半份憑證。

比對過 cockpit-tools（2026-09-13 的資料目錄）：它每個 Antigravity 帳號只存 `email` 與 `refresh_token`，沒有任何 access token 或 IDE 狀態快照，所以切換當下必然是自己去換 token。實測該 refresh token 仍可換到帶 `openid` scope 的回應（含 `id_token`），因此 AspaceI 的授權 scope 也補上 `openid`，自己登入的帳號才拿得到 id_token。這台 Mac 上現行的 Antigravity 把登入放在 `~/.gemini/jetski-standalone-oauth-token`，Application Support 內沒有 `state.vscdb`（舊版 Antigravity IDE 才有）。Claude Desktop、VS Code 的登入存在各自加密的儲存區，只能「設為目前帳號」（僅影響 AspaceI 內的粗體標示）。

流程由 `InstanceManager.switchDefault` 負責：官方 App 在執行時先確認 → SIGTERM 並等到主程序結束（最多 10 秒，逾時則不切換）→ `AccountManager.switchDefaultClient` 寫檔、記錄 `defaultClientAccountIDs`、設為目前帳號 → 重新開啟 App。

`defaultClientAccountIDs`（UserDefaults）記錄哪個帳號正在官方 App 裡；沒有紀錄時視為本機匯入的帳號。這個帳號的影響：
- 每輪同步官方檔案時寫回的是它，不是固定寫回本機帳號（否則切換後會把 B 的 token 寫進 A）。Codex 另比對 id_token 的 email，對不上就不寫。
- 它的 token 交給官方 App 換新，AspaceI 不輪替。
- 啟動時目前帳號（粗體）與它對齊。

刪除帳號需二次確認；刪掉本機匯入的帳號後，啟動時的自動匯入會略過該平台，直到使用者按「讀取這台 Mac」。

App 以 bundle identifier 尋找（`NSWorkspace.urlForApplication(withBundleIdentifier:)`），因為 App 會改名：Codex 現在是 `ChatGPT.app`（`com.openai.codex`）。
