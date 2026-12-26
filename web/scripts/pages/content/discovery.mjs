// Each entry is a pair of complete answers, not a permutation of search terms.
export const checked = "2026-12-26";
export const topics = {
  faq: [
    ["Questions before you send a file", "发送文件前的常见问题"],
    [
      "Check who needs an account, what the receiver can access and what to do if a transfer stops.",
      "了解谁需要登录、对方能访问什么，以及传输停住时先检查哪里。",
    ],
    ["Which code should I share?", "该分享哪个码？"],
    [
      "A pairing code lets the recipient join a live session. Share it privately with the intended person. The optional verification code is for comparing the two screens over a separate trusted channel. It cannot join a session.",
      "配对码让接收方加入实时会话，请私下发给指定的人。可选的校验码用来通过另一个可信渠道比对两块屏幕，不能用于加入会话。",
    ],
    ["Is it free if the devices are far apart?", "异地传输也免费吗？"],
    [
      "Same-network direct sessions are free. For a browser session across networks, the creator signs in. Billable relayed traffic uses that account’s allowance. Joining by code does not require sign-in. Check your plan before sending a large folder.",
      "同网直传免费。浏览器跨网配对由创建者登录，计入额度的中继流量使用创建者的套餐额度。凭码加入无需登录。发大文件夹前请先查看套餐。",
    ],
    ["Can the recipient download tomorrow?", "对方能明天再下载吗？"],
    [
      "Use a stored link and choose an expiry that covers the pickup time. Options are 1 hour, 1 day, 3 days, 7 days and 14 days, subject to the plan. For a one-time link, the first ciphertext bytes use the only download slot, even if interrupted. Keep your original and create a fresh link if this happens.",
      "使用存储下载链接，选择能覆盖领取时间的有效期。可选 1 小时、1 天、3 天、7 天或 14 天，受套餐限制。一次性链接开始发送密文就会用完唯一的下载次数，即使中途断线也算。请保留原文件，遇到这种情况重新创建链接。",
    ],
    ["Why does a link fail to open?", "链接打不开怎么办？"],
    [
      "Ask the sender to check the expiry and download count. Make sure the link still includes its complete fragment. Never paste the link into a public ticket. A missing key cannot be reconstructed by support.",
      "请发送方查看有效期和剩余次数，检查链接的片段是否完整。切勿把完整链接粘贴到公开工单中。客服无法找回丢失的密钥。",
    ],
    ["Where should I look for a received file?", "接收的文件在哪里？"],
    [
      "In a browser, check Downloads or the folder you picked. In My Devices check the receiver’s selected folder or app storage. If it still says Uploaded, verify that the receiving app is running and approvals are complete.",
      "浏览器请查看下载列表或所选目录。“我的设备”请检查接收端设置的目录或应用存储。如果仍显示已上传，请确认接收应用正在运行，且已完成接收确认。",
    ],
  ],
  about: [
    ["About Relayium", "关于 Relayium"],
    [
      "Secure file and text transfer between your devices. Open two browsers for a quick handoff, send a private link, or deliver a file to your own computer, phone or server.",
      "在你的设备之间安全传输文件和消息。可以用两个浏览器即时互传，发加密链接供人稍后领取，或把文件投递到自己的手机、电脑和服务器。",
    ],
    ["What can I do without an account?", "不注册能做什么？"],
    [
      "Open Relayium on the same network, choose the other screen and accept the file there. You can also join someone’s cross-network session or download a link. Creating that session or link requires sign-in.",
      "同一网络下用两台设备打开网页，选中对方，在接收端确认即可。也能凭码加入跨网络会话或下载别人分享的文件。创建配对码或下载链接需要登录。",
    ],
    ["What stays on the server?", "服务器会留下什么？"],
    [
      "Same-network files go directly between browsers. Cross-network browser sessions use a relay that carries ciphertext. Stored links and queued deliveries keep encrypted data for later pickup. Routing, size and timing metadata can still be visible.",
      "同网浏览器直传文件。跨网络浏览器会话通过中继传输密文。下载链接和排队投递会暂存加密数据，供稍后领取。服务端仍可能看到路由、大小和时间等元数据。",
    ],
    ["What is open source?", "哪些部分开源？"],
    [
      "The server, web client and CLI use AGPL-3.0. The apps use Apache-2.0. You can run your own service. Hosted usage is subject to plan limits, even on the free tier.",
      "服务端、网页端和命令行采用 AGPL-3.0，应用采用 Apache-2.0。你可以自行部署。使用官方托管服务时，免费方案也有额度限制。",
    ],
  ],
  "transfer-modes": [
    ["Which transfer mode fits?", "选择适合你的传输方式"],
    [
      "Start with the receiver. Are they online now, will they open a link later, or is this one of your own enrolled devices?",
      "先看接收方。对方现在在线、打算稍后打开链接，还是你自己的已登记设备？",
    ],
    ["When do I use a link?", "什么时候该用下载链接？"],
    [
      "For someone else who cannot stay online, create a stored link. Send the entire link privately. Anyone with it may be able to download. Set the shortest useful expiry and check whether a test download will consume its only use.",
      "如果对方不能一直在线，就创建存储下载链接。通过私密渠道发送完整链接，拿到链接的人可能都能下载。尽量缩短有效期，试下载前确认是否只有一次机会。",
    ],
    ["Does text work like a file?", "文本和文件的行为一样吗？"],
    [
      "Live text needs both screens online. Relayium keeps no live message history on the server. Either device can keep a copy. Messages to your own devices use a separate inbox on supported apps, where local history can persist.",
      "实时文本需要双方在线，服务端不保留实时消息历史，但任一设备都能另存。支持“我的设备”的客户端另有设备收件箱，设备消息可保留本机记录。",
    ],
  ],
  "large-file-transfer": [
    [
      "Sending a 10, 50 or 100 GB file",
      "如何传输 10 GB、50 GB 或 100 GB 的大文件",
    ],
    [
      "Choose the path before starting a large video or folder. Realtime has no server-imposed file size cap, but browser memory, disk space, session duration and relayed traffic still matter.",
      "传大视频或文件夹前先选路径。实时模式没有服务端单文件大小上限，仍受浏览器内存、磁盘空间、会话时长和中继流量限制。",
    ],
    ["Two nearby machines", "两台设备在身边"],
    [
      "Use the same network. On the receiving desktop, try Chrome or Edge with a writable folder and confirm streaming to disk is available. Start with a small sample. If the browser can only buffer in memory, avoid multi-gigabyte transfers. A warning around 256 MB is a precaution, not a measured ceiling.",
      "先连同一网络。在接收端电脑上使用 Chrome 或 Edge，选择可写目录，先用小文件确认可以流式写盘。若只能在内存中缓存，就别直接传几 GB 的文件。约 256 MB 的提醒是预防措施，并非实测上限。",
    ],
    ["How long will it take?", "需要多久？"],
    [
      "At a sustained 100 Mbit/s, 10 GB takes at least 13 minutes 20 seconds, 50 GB about 67 minutes and 100 GB about 133 minutes. These are decimal size estimates before overhead, not speed tests. Keep both machines awake, check free space and verify the result before removing the source.",
      "按持续 100 Mbit/s、十进制容量计算，10 GB 至少用 13 分 20 秒，50 GB 约 67 分钟，100 GB 约 133 分钟。这里只是忽略开销的估算。两端保持唤醒，检查剩余空间，核对结果后再处理源文件。",
    ],
    ["Across networks or after an interruption", "跨网或中断后怎么办？"],
    [
      "A hosted link cannot carry a 10, 50 or 100 GB file. On 2026-12-26 the upload limit on relayium.com was 512 MiB including encryption overhead. For live pairing, check the code creator’s remaining traffic and session duration. After a short interruption keep both pages open for reconnection. Closing a tab ends that session. A large folder may exceed 1,000 files per browser batch. Split it into named batches or use CLI sync and preview the differences before retrying.",
      "官网加密下载链接无法承载单个 10、50 或 100 GB 文件。2026-12-26 核对的上传上限为 512 MiB，需预留加密开销。跨网实时配对先查创建方的剩余流量和会话时长。短暂断线时保留两端页面等待重连，关闭标签页会结束会话。文件夹若超过浏览器每批 1,000 个文件的限制，可分批命名，或使用命令行同步，重试前预览差异。",
    ],
  ],
  "how-to/iphone-windows": [
    [
      "Send files between iPhone and Windows without USB",
      "iPhone 和 Windows 电脑如何无线互传文件",
    ],
    [
      "Use Safari and a PC browser on the same Wi-Fi. No cable, Bluetooth pairing, app install or account is required for this transfer.",
      "在同一 Wi-Fi 下，用 iPhone 的 Safari 和电脑浏览器即可互传，无需数据线、蓝牙配对、安装或注册。",
    ],
    ["iPhone to PC", "从 iPhone 发到电脑"],
    [
      "Open Relayium on both screens. On iPhone, select the PC and choose a photo or a file in Files. Check the name and size on Windows before accepting. Keep Safari in the foreground until delivery completes.",
      "两端打开 Relayium。在 iPhone 上选择电脑，从照片或“文件”中选取内容。在 Windows 上核对文件名和大小后接收。传完之前保持 Safari 在前台。",
    ],
    ["PC to iPhone", "电脑发到 iPhone"],
    [
      "Pick the iPhone on the PC, drag in a small PDF and accept it in Safari. Open the browser’s downloads and use Share to move it to Files. Browser downloads and files saved by the iOS app are in separate locations.",
      "在电脑选择 iPhone，先拖入小 PDF，在 Safari 确认接收。打开浏览器下载列表，用分享菜单存到“文件”。浏览器下载目录和 iOS 应用的接收目录是分开的。",
    ],
    ["No device appears?", "看不到对方？"],
    [
      "Confirm both screens are awake. Guest Wi-Fi may isolate clients. Switch to cross-network mode if necessary. The code creator signs in and the other person joins with the code.",
      "先确认两端屏幕保持唤醒。访客网络可能隔离设备。必要时切换到跨网络模式，由创建者登录，另一端凭码加入。",
    ],
  ],
  "how-to/android-mac": [
    [
      "Transfer files from Android to Mac and back",
      "安卓与 Mac 互传文件，无需蓝牙",
    ],
    [
      "For a quick handoff, open the site on your phone and Mac on the same Wi-Fi. For repeated deliveries to your own Mac, set up Device Inbox instead.",
      "临时互传时，让手机和 Mac 连上同一个 Wi-Fi 并打开网页。经常给自己的 Mac 发文件，可以设置设备收件箱。",
    ],
    ["Move a photo to your Mac", "把照片传到 Mac"],
    [
      "Choose the Mac from the phone, select an image from the Android picker and accept it on the Mac. For the reverse direction, choose the phone on the Mac and drag in a file from Finder. On Android, check your browser’s downloads.",
      "在手机上选中 Mac，通过安卓文件选择器挑照片，在 Mac 上确认。反向发送时，在 Mac 选择手机，从访达拖入文件。接收后查看安卓浏览器的下载列表。",
    ],
    ["Send to a Mac you use every day", "经常发送到同一台 Mac"],
    [
      "In the Mac app, sign in, choose a receive folder and enable receiving. Use the same account in the phone browser and choose the Mac in My Devices. Closing the Mac window is fine, quitting the app stops receiving.",
      "在 Mac 应用登录、选择接收目录并启用接收。手机浏览器登录同一账号，在“我的设备”选择 Mac。关闭窗口后仍可接收，退出应用后停止接收。",
    ],
  ],
  "how-to/iphone-linux": [
    [
      "Send a file from iPhone to Linux",
      "iPhone 如何把文件发给 Linux 电脑或服务器",
    ],
    [
      "A Linux desktop with a browser and a headless server need different setup. Neither requires mounting your phone as a drive.",
      "带浏览器的 Linux 桌面和没有图形界面的服务器用法不同，两者都无需将手机挂载为磁盘。",
    ],
    ["Linux desktop", "Linux 桌面"],
    [
      "On the same network open Relayium in Safari and a Linux browser. Select the Linux machine, pick a file, then approve on the desktop. To receive on iPhone, keep Safari open and test a small file first.",
      "在同一网络下，用 Safari 和 Linux 浏览器打开网页。手机选择 Linux 设备和文件，在电脑端接收。反向传输时，保持 Safari 打开并先试传一个小文件。",
    ],
    ["Linux without a screen", "没有屏幕的 Linux 服务器"],
    [
      "Enroll the server using the service guide below. In Safari, sign in to the same account and choose the enrolled server under My Devices. Wait for Saved and check the configured receive folder. A public download link cannot instruct a server to write a file.",
      "按下方常驻服务指南登记服务器。在 Safari 登录相同账号，进入“我的设备”选择已登记服务器。等到显示已保存，再检查接收目录。公开下载链接不能命令服务器写入文件。",
    ],
  ],
  "guides/remote-nas": [
    [
      "Send files to a NAS or offline computer from a browser",
      "从浏览器远程发文件到 NAS 或离线电脑",
    ],
    [
      "Device Inbox queues encrypted deliveries to your own enrolled receiver. The receiver connects out. You don’t need to publish the NAS admin interface.",
      "设备收件箱会为自己已登记的接收端排队保存加密投递。接收端主动向外连接，无需公开 NAS 管理界面。",
    ],
    ["Before leaving home", "出门前准备"],
    [
      "Check that the NAS can run the supported Linux receiver. Choose a dedicated writable directory, enroll the device and try a small delivery. If your NAS cannot run it, a supported always-on computer with an authorized mounted folder can receive instead. Check the mount before each job.",
      "确认 NAS 能运行受支持的 Linux 接收端。指定可写目录，登记后先试投小文件。不支持的 NAS 可改用常开的受支持电脑，挂载已授权的共享目录。每次任务前确认挂载仍然有效。",
    ],
    ["Check delivery while away", "在外如何确认投递"],
    [
      "Sign in from the browser and choose the receiver in My Devices. Uploaded means the transfer is queued, not that the file is on the NAS. Bring the receiver online before expiry. Check the service, disk space and pending approvals if Saved never appears.",
      "在浏览器登录，在“我的设备”里选择接收端。上传只表示已经排队，不能证明写入了 NAS。在过期前让接收端上线。迟迟不显示已保存时检查服务、磁盘空间和待确认请求。",
    ],
    ["Backups between servers", "服务器之间的自动备份"],
    [
      "For recurring directory copies, use the SSH backup or sync guide. Verify the existing SSH connection, preview the proposed paths and test restoration to a separate directory before scheduling. Device Inbox is a delivery queue, not a mirrored filesystem.",
      "定时复制目录可选择 SSH 备份或同步。先核对已有的 SSH 连接，预览计划路径，在独立目录验证恢复后再定时运行。设备收件箱负责投递，不会自动镜像目录。",
    ],
  ],
  benchmarks: [
    ["Browser file transfer benchmarks", "浏览器文件传输实测"],
    [
      "How much does file count change the wait? Here are local measurements from two Chrome contexts with the same total payload and different file counts.",
      "相同总容量，文件数量会让等待时间变化多少？以下是两个 Chrome 上下文在同一台机器上的测量结果。",
    ],
  ],
};
