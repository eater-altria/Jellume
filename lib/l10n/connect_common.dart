const connectCommonMessages = <String, List<String>>{
  '本地网络访问受限。请在系统设置中允许 Jellume 访问本地网络，然后重试。': [
    'Local network access is restricted. Allow Jellume to use the local network in system settings, then try again.',
    '本機網路存取受限。請在系統設定中允許 Jellume 存取本機網路，然後再試一次。',
    'ローカルネットワークへのアクセスが制限されています。システム設定で Jellume のローカルネットワークへのアクセスを許可してから、もう一度お試しください。',
  ],
  '用这部手机扫码': ['Scan with this phone', '用這部手機掃碼', 'このスマホでスキャン'],
  '如要用遥控手机扫码，请先用电视遥控器选择“用这部手机扫码”。': [
    'To use the phone that controls this TV, first select “Scan with this phone” using the TV remote.',
    '如要用遙控手機掃碼，請先用電視遙控器選擇「用這部手機掃碼」。',
    '操作中のスマホを使うには、テレビのリモコンで「このスマホでスキャン」を選んでください。',
  ],
  '请用系统相机扫描新二维码，切换应用不会中断本次配置。': [
    'Scan the new QR code with the system camera. You can now switch apps without ending setup.',
    '請用系統相機掃描新 QR Code，切換 App 不會中斷本次設定。',
    '標準のカメラで新しい QR コードを読み取ってください。アプリを切り替えても設定を続けられます。',
  ],
  "编辑": ["Edit", "編輯", "編集"],
  "从媒体库添加": ["Add from library", "從媒體庫加入", "ライブラリから追加"],
  "在电视上浏览": ["Browse on TV", "在電視上瀏覽", "テレビで探す"],
  "Jellume Connect 已连接": [
    "Jellume Connect is connected",
    "Jellume Connect 已連線",
    "Jellume Connect に接続中",
  ],
  "连接请求无效，请重新扫码": [
    "Invalid connection request. Scan again.",
    "連線請求無效，請重新掃碼",
    "接続要求が無効です。もう一度スキャンしてください",
  ],
  "此设备不支持该操作": [
    "This device doesn’t support that action.",
    "此裝置不支援該操作",
    "このデバイスでは操作できません",
  ],
  "请先在电视上完成当前操作": [
    "Finish the current action on the TV first.",
    "請先在電視上完成目前的操作",
    "テレビで現在の操作を完了してください",
  ],
  "电视画面已变化，请重试": [
    "The TV screen changed. Try again.",
    "電視畫面已變更，請重試",
    "テレビの画面が変わりました。もう一度お試しください",
  ],
  "此设备没有该操作的权限": [
    "This device doesn’t have permission to do that.",
    "此裝置沒有該操作的權限",
    "このデバイスには操作の権限がありません",
  ],
  "设备尚未获得授权，请重新扫码": [
    "Device not authorized. Scan again.",
    "裝置尚未獲得授權，請重新掃碼",
    "このデバイスは未承認です。もう一度スキャンしてください",
  ],
  "两台设备的 Connect 版本不兼容": [
    "The devices use incompatible Connect versions.",
    "兩台裝置的 Connect 版本不相容",
    "Connect のバージョンに互換性がありません",
  ],
  "二维码已失效，请重新扫码": [
    "QR code expired. Scan a new one.",
    "QR 碼已失效，請重新掃碼",
    "QR コードの有効期限が切れました。もう一度スキャンしてください",
  ],
  "已与电视断开连接": ["Disconnected from the TV", "已與電視中斷連線", "テレビとの接続を解除しました"],
  "连接超时，请稍后重试": [
    "Connection timed out. Try again later.",
    "連線逾時，請稍後重試",
    "接続がタイムアウトしました。後でもう一度お試しください",
  ],
  "电视上的内容已更改，请重试": [
    "The content on the TV changed. Try again.",
    "電視上的內容已變更，請重試",
    "テレビの内容が変わりました。もう一度お試しください",
  ],
  "另一台设备正在输入": [
    "Someone is typing on another device.",
    "另一台裝置正在輸入",
    "別のデバイスで入力中です",
  ],
  "请先在电视上选择输入框": [
    "Select a text field on the TV first.",
    "請先在電視上選擇輸入欄位",
    "テレビで入力欄を選択してください",
  ],
  "电视上暂无正在播放的内容": [
    "Nothing is playing on the TV.",
    "電視上目前沒有播放內容",
    "テレビで再生中の作品はありません",
  ],
  "此电视尚未配置对应的媒体源。": [
    "This media source isn’t set up on the TV.",
    "此電視尚未設定對應的媒體來源。",
    "このテレビには対応するメディアソースが未設定です。",
  ],
  "找到多个匹配项，请在电视上选择": [
    "Multiple matches found. Choose one on the TV.",
    "找到多個符合項目，請在電視上選擇",
    "複数の候補が見つかりました。テレビで選択してください",
  ],
  "找不到对应的媒体文件": [
    "Matching media file not found.",
    "找不到對應的媒體檔案",
    "対応するメディアファイルが見つかりません",
  ],
  "此操作暂时不可用": [
    "This action is temporarily unavailable.",
    "此操作暫時無法使用",
    "現在この操作は利用できません",
  ],
  "无法保存配对信息，请检查设备存储": [
    "Can’t save pairing. Check device storage.",
    "無法儲存配對資訊，請檢查裝置儲存空間",
    "ペアリング情報を保存できません。ストレージを確認してください",
  ],
  "无法连接电视，请检查局域网和设备权限": [
    "Can’t reach the TV. Check your local network and permissions.",
    "無法連線至電視，請檢查區域網路和裝置權限",
    "テレビに接続できません。ローカルネットワークと権限を確認してください",
  ],
  "无法使用相机，请检查相机权限": [
    "Camera unavailable. Check camera permissions.",
    "無法使用相機，請檢查相機權限",
    "カメラを使用できません。カメラの権限を確認してください",
  ],
  "操作过于频繁，请稍后重试": [
    "Too many requests. Try again shortly.",
    "操作過於頻繁，請稍後重試",
    "操作が多すぎます。しばらくしてからお試しください",
  ],
  "电视播放队列已满": ["The TV queue is full.", "電視播放佇列已滿", "テレビの再生キューがいっぱいです"],
  "请在两台设备上选择同一媒体账号": [
    "Select the same media account on both devices.",
    "請在兩台裝置上選擇相同的媒體帳號",
    "両方のデバイスで同じメディアアカウントを選択してください",
  ],
  "该操作已处理": ["That action was already processed.", "該操作已處理", "この操作は処理済みです"],
};
