(() => {
  // ===== Bilingual Dictionary (ZH / EN) =====
  const i18n = {
    zh: {
      page_title: "Bat — 零硬件超声波随航自动排屏",
      nav_overview: "概览",
      nav_demo: "交互演示",
      nav_tech: "核心原理",
      nav_brand: "Bat 视觉",
      nav_downloads: "下载",
      nav_guide: "安装指南",
      nav_dl_btn: "立即下载",

      hero_eyebrow: "Bat · 超声波回声定位 · 零额外硬件",
      hero_title_1: "放下 iPad，",
      hero_title_2: "随航无感归位。",
      hero_subtitle:
        "像蝙蝠一样用声音感知空间：MacBook 内建双扬声器发射 480 ms 超短时分复用（TDM）超声波脉冲，随航接入瞬间自动触发，结合自适应微声防炸音与 iPad 陀螺仪/气压计融合，左、右、正上、正下自动排屏。",
      hero_cta_mac: "下载 macOS 版",
      hero_cta_ipad: "下载 iPadOS (.ipa)",
      hero_cta_github: "GitHub 源码",
      pill_1: "480 ms 极速超声",
      pill_2: "随航接入自动测位",
      pill_3: "放歌防炸音 · 自适应微声",
      pill_4: "免安装 Safari 即可给朋友体验",
      cover_badge_sub: "macOS 菜单栏宿主 (🦇) · iPad 后台伴侣 / 网页零安装版",

      sim_kicker: "Interactive Simulation",
      sim_title: "四向空间定位交互演示",
      sim_desc: "点击任意方位，模拟 MacBook 左右扬声器分时发射超声波、iPad 采集 TDOA 与倾角并自动更新 macOS 副屏坐标。",
      sim_left: "⬅ 左侧 (Left)",
      sim_right: "➡ 右侧 (Right)",
      sim_top: "⬆ 正上方 (Top)",
      sim_bottom: "⬇ 正下方 (Bottom)",
      sim_mac_sub: "内建双扬声器 L / R",
      sim_k_pos: "判定方位",
      sim_k_dt: "相对时差 Δt",
      sim_k_dn: "采样差 Δn (48 kHz)",
      sim_k_path: "声程差",
      sim_k_pitch: "屏幕倾角 Pitch",
      sim_k_alt: "气压高度变化 Δh",
      sim_k_origin: "Sidecar 目标坐标",
      sim_k_conf: "有效对 / 置信度",
      sim_note: "* 演示为物理模型实时估算（基线间距 28 cm，声速 343 m/s）；实际桌面 SNR 受距离、朝向与环境反射影响。",

      tech_kicker: "Architecture & DSP",
      tech_title: "三阶段混合感知管线",
      tech_desc: "不需要摄像头、UWB 标签或额外传感器——把两台 Apple 设备自带的声学与惯性硬件榨干。",
      t1_title: "同频 TDM 极速无感发声",
      t1_desc:
        "左声道在 t=0、右声道在同一 DAC 时钟下精确滞后 +75 ms 发射 45 ms 的 17.8–19.3 kHz 线性调频信号；支持自适应微声档（高信噪比自动降到 55% 音量）与放歌防炸音保护，消除跨设备时钟同步和听感突兀。",
      t2_title: "vDSP 首达峰 + 2/3 共识剔除",
      t2_desc:
        "macOS 端用 Accelerate/vDSP 向量化 FFT 解析包络匹配滤波，取首达峰亚采样插值，并自动剔除 3 组脉冲中受多径反射偏移的 1 组离群点；结果不确定时 1 秒内自动增强重测。",
      t3_title: "随航秒级感知与 IMU 融合",
      t3_desc:
        "监听随航屏幕接入事件并自动抗 awdl0 切网重连，连接后立即后台测位；25 Hz 纯陀螺仪状态机在搬动放稳 0.75s 后唤醒，结合倾角 pitchDeg 与气压计 Δh 精准拆分上下左右。",
      diag_title: "TDM 单 DAC 立体声发射时序（每轮 3 组脉冲，约 480 ms）",
      diag_left: "左声道 (17.8–19.3 kHz)",
      diag_right: "右声道 (延迟 +75 ms)",
      diag_gap: "测量窗口 0.80 s",

      brand_kicker: "Visual Identity",
      brand_title: "Bat 图标与主视觉设计",
      brand_desc: "以蝙蝠超声波回声定位为灵感：午夜深空渐变底色搭配磨砂银白几何蝙蝠剪影与对称青绿声波弧，一眼传达「无感超声 · 随航自动归位」。",
      icon_meta: "Bat Icon · 1024 × 1024 PNG / ICNS（适配 macOS & iPadOS）",
      cover_meta: "Bat Hero Cover · 1920 × 1080 (16:9) PNG",
      dl_png: "下载 PNG",
      dl_svg: "下载 SVG",

      metrics_1: "macOS 自动化自测通过",
      metrics_2: "3 组 TDM 超声脉冲总时长",
      metrics_3: "合成信号亚采样误差（采样点）",
      metrics_4: "第三方依赖（纯原生 Apple 框架）",

      dl_kicker: "Downloads · v1.1.0",
      dl_title: "下载与零安装分享",
      dl_desc: "自己用推荐原生双端（支持随航全后台保活）；<strong>想分享给朋友快速体验？完全不用折腾 IPA</strong>，直接用内置 Safari 网页伴侣版打开即可！",
      dl_mac_badge: "推荐 · macOS 14+",
      dl_mac_title: "macOS 菜单栏宿主",
      dl_mac_desc: "即开即用的 UltraSidecar.app，内含 TDM 超声发射、音量临时提权恢复、CoreGraphics 自动排屏与 CLI 工具。",
      dl_mac_l1: "Apple Silicon 原生 Release 构建",
      dl_mac_l2: "锁定内建扬声器，连着 AirPods 也不误播",
      dl_mac_l3: "仅排明确的 Sidecar 屏，支持一键恢复布局",
      dl_mac_btn: "下载 UltraSidecar-macOS.zip",

      dl_ipad_badge: "iPadOS 17+",
      dl_ipad_title: "iPadOS 原生伴侣端",
      dl_ipad_desc: "未签名 Release <code>.ipa</code>，配合 Sideloadly 用个人 Apple ID 即可安装（不越狱、不影响 AppleCare+）。",
      dl_ipad_l1: "纯陀螺仪 + 气压计自动触发（无磁力计漂移）",
      dl_ipad_l2: "独立 AVAudioPlayer 后台保活 + 自动恢复",
      dl_ipad_l3: "Bonjour 零配置发现，支持远程触发开关",
      dl_ipad_btn: "下载 UltraSidecarCompanion.ipa",

      dl_src_badge: "Source + Web Bridge",
      dl_src_title: "给朋友零安装体验（Safari 网页版 + 源码）",
      dl_src_desc: "朋友的 iPad 不用装 IPA、不用 Sideloadly！Mac 运行本地 HTTPS 桥接后，iPad 直接用 Safari 打开局域网链接即可体验超声排屏。",
      dl_src_l1: "不装 iPad App 也能用 Safari 快速体验",
      dl_src_l2: "含完整测试套件与跨端协议定义",
      dl_src_l3: "支持 GitHub Actions 云端免 Xcode 编译 IPA",
      dl_src_btn: "下载 UltraSidecar-complete.zip",

      guide_kicker: "Quick Start",
      guide_title: "安装与使用指南",
      guide_desc: "首次配置仅需几分钟，后续开机与随航连接均可自动完成。",
      tab_ipad: "iPadOS 安装 (Sideloadly)",
      tab_mac: "macOS 安装",
      tab_web: "免安装 Safari 网页版",

      ipad_s1: "<strong>下载工具：</strong>在 Mac 上打开 <a href=\"https://sideloadly.io/\" target=\"_blank\" rel=\"noopener\" style=\"color:var(--cyan)\">Sideloadly</a>（首次打开若被拦截，在「系统设置 → 隐私与安全性」点「仍要打开」）。",
      ipad_s2: "<strong>连接与签名：</strong>用 USB 线连接 iPad 并点「信任此电脑」，将 <code>UltraSidecarCompanion.ipa</code> 拖入 Sideloadly，填入个人 Apple ID 点 <strong>Start</strong>。",
      ipad_s3: "<strong>信任证书：</strong>安装完成后，在 iPad 打开「设置 → 通用 → VPN 与设备管理」信任自己的 Apple ID，并确认「隐私与安全性 → 开发者模式」已开启。",
      ipad_s4: "<strong>开始使用：</strong>打开桌面上的 UltraSidecar，允许本地网络、麦克风与运动权限，即可自动连上 Mac 菜单栏的 📡 图标。",

      mac_s1: "<strong>解压安装：</strong>下载 <code>UltraSidecar-macOS.zip</code> 解压后将 <code>UltraSidecar.app</code> 拖入「应用程序」文件夹（也可下载源码包运行 <code>./install_mac.sh</code> 自动安装并配置开机自启）。",
      mac_s2: "<strong>首次打开：</strong>顶部菜单栏会出现 <code>📡</code> 图标，可一键开关「自动调整随航屏幕位置」「测位时临时满音量并恢复」「允许自动解除静音」及「恢复上次随航布局」。",
      mac_s3: "<strong>从源码运行自测：</strong>如需验证声学与融合算法，可在终端执行：",

      web_s1: "<strong>启动本地 HTTPS 桥接：</strong>解压源码包后执行以下命令（零第三方 Python 依赖）：",
      web_s2: "<strong>iPad Safari 打开：</strong>在同一 Wi-Fi 下访问终端打印的 <code>https://&lt;Mac局域网IP&gt;:8443</code>，信任自签名证书并授权麦克风与动作权限即可按需测位。",
      web_s3: "<strong>说明：</strong>切回随航全屏后 iPadOS 会挂起后台 Safari，因此持续后台自动触发请优先使用原生 iPadOS App。",

      safety_title: "安全与物理边界说明：",
      safety_body:
        "17.8–19.3 kHz 对部分年轻听觉或近距离高音量仍可能可闻；当前原生 Bonjour + TCP 协议面向个人可信局域网，尚未包含设备配对与 TLS 双向认证，请勿在公共 Wi-Fi 开启自动排屏与远程触发；纯双扬声器声程差无法独立区分上下，top/bottom 判断依赖屏幕倾角与可选气压计。",

      footer_note: "Bat (UltraSidecar) · 零硬件超声波随航自动排屏 · 零第三方依赖",
      footer_repo: "GitHub 仓库",
      footer_ci: "Actions 云端打包",
      footer_top: "回到顶部",
    },
    en: {
      page_title: "Bat — Zero-Hardware Ultrasonic Positioning for Sidecar",
      nav_overview: "Overview",
      nav_demo: "Live Demo",
      nav_tech: "How It Works",
      nav_brand: "Bat Identity",
      nav_downloads: "Downloads",
      nav_guide: "Install Guide",
      nav_dl_btn: "Download",

      hero_eyebrow: "Bat · Ultrasonic Echolocation · Zero Extra Hardware",
      hero_title_1: "Place Your iPad.",
      hero_title_2: "Sidecar Snaps Silently.",
      hero_subtitle:
        "Spatial awareness inspired by bats: 480 ms ultra-fast TDM ultrasonic chirps from your MacBook's stereo speakers trigger automatically on Sidecar attach, with adaptive whisper-quiet volume, active-media protection, and gyro/barometer 4-way snapping.",
      hero_cta_mac: "Download for macOS",
      hero_cta_ipad: "Download iPadOS (.ipa)",
      hero_cta_github: "GitHub Source",
      pill_1: "480 ms Fast Chirp",
      pill_2: "Auto-Trigger on Sidecar",
      pill_3: "Whisper-Quiet & Anti-Blast",
      pill_4: "Zero-Install Safari Sharing",
      cover_badge_sub: "macOS Menu Bar Host (🦇) · iPad Companion / Zero-Install Web",

      sim_kicker: "Interactive Simulation",
      sim_title: "4-Way Spatial Positioning Demo",
      sim_desc: "Select any placement around the MacBook to visualize TDM speaker chirps, simulated TDOA/tilt telemetry, and target Sidecar coordinates.",
      sim_left: "⬅ Left",
      sim_right: "➡ Right",
      sim_top: "⬆ Above (Top)",
      sim_bottom: "⬇ Below (Bottom)",
      sim_mac_sub: "Built-in Stereo L / R",
      sim_k_pos: "Detected Placement",
      sim_k_dt: "Differential Δt",
      sim_k_dn: "Sample Offset Δn (48 kHz)",
      sim_k_path: "Path Difference",
      sim_k_pitch: "Screen Pitch",
      sim_k_alt: "Barometer Δh",
      sim_k_origin: "Sidecar Target Origin",
      sim_k_conf: "Valid Pairs / Confidence",
      sim_note: "* Interactive estimate based on 28 cm speaker baseline and 343 m/s speed of sound. Real-world SNR depends on distance, orientation, and room acoustics.",

      tech_kicker: "Architecture & DSP",
      tech_title: "Three-Stage Hybrid Sensing Pipeline",
      tech_desc: "No cameras, no UWB tags, no dongles—just precision signal processing over the speakers, microphone, and IMU already inside your MacBook and iPad.",
      t1_title: "Same-Band TDM Chirps",
      t1_desc:
        "Empirical testing showed steep iPad mic roll-off above 19.5 kHz. Firing Left at t=0 and Right at t=+100 ms in the same 17.8–19.3 kHz band from a single DAC eliminates clock sync and frequency-response bias.",
      t2_title: "vDSP First-Arrival DSP",
      t2_desc:
        "Single-pass FFT analytic matched filtering via Accelerate/vDSP (Hamming-weighted reference suppresses sidelobes), parabolic sub-sample interpolation, and ≥2/3 consistent pair gating to reject desk multipath.",
      t3_title: "IMU Trigger & Vertical Fusion",
      t3_desc:
        "A 25 Hz pure-gyro/accel state machine (magnetometer-free to avoid speaker/folio magnets) triggers only after pick-up, move, and settle. Screen pitch and CMAltimeter Δh separate above vs. below when centered.",
      diag_title: "TDM Single-DAC Stereo Timing (3 pairs, ~645 ms burst)",
      diag_left: "Left Channel (17.8–19.3 kHz)",
      diag_right: "Right Channel (+100 ms offset)",
      diag_gap: "1.20 s capture window",

      brand_kicker: "Visual Identity",
      brand_title: "App Icon & Cover Design",
      brand_desc: "Deep midnight obsidian backdrop paired with electric cyan, indigo, and emerald wavefront arcs and seamless aurora displays communicating acoustic Sidecar snapping.",
      icon_meta: "App Icon · 1024 × 1024 PNG / SVG (macOS & iPadOS)",
      cover_meta: "Hero Cover · 1920 × 1080 (16:9) PNG / SVG",
      dl_png: "Download PNG",
      dl_svg: "Download SVG",

      metrics_1: "macOS automated tests passing",
      metrics_2: "iPadOS IMU state-machine tests",
      metrics_3: "Synthetic sub-sample error (samples)",
      metrics_4: "Third-party deps (100% native Apple)",

      dl_kicker: "Downloads · v1.0.0",
      dl_title: "Download UltraSidecar",
      dl_desc: "Grab the ready-to-run macOS app bundle, cloud-built unsigned iPadOS <code>.ipa</code>, or complete source package with web bridge.",
      dl_mac_badge: "Recommended · macOS 14+",
      dl_mac_title: "macOS Menu Bar Host",
      dl_mac_desc: "Ready-to-run UltraSidecar.app bundling TDM emission, temporary volume boost/restore, CoreGraphics arrangement, and CLI.",
      dl_mac_l1: "Native Apple Silicon Release build",
      dl_mac_l2: "Locks to built-in speakers even with AirPods",
      dl_mac_l3: "Targets explicit Sidecar display + one-click undo",
      dl_mac_btn: "Download UltraSidecar-macOS.zip",

      dl_ipad_badge: "iPadOS 17+",
      dl_ipad_title: "iPadOS Companion App",
      dl_ipad_desc: "Unsigned Release <code>.ipa</code> ready to sideload via Sideloadly using a personal Apple ID (no jailbreak, AppleCare+ safe).",
      dl_ipad_l1: "Pure gyro + barometer auto-trigger (no compass drift)",
      dl_ipad_l2: "Decoupled AVAudioPlayer background keep-alive",
      dl_ipad_l3: "Zero-config Bonjour discovery + remote-trigger toggle",
      dl_ipad_btn: "Download UltraSidecarCompanion.ipa",

      dl_src_badge: "Source + Web Bridge",
      dl_src_title: "Complete Source & Web Bridge",
      dl_src_desc: "Full MacApp, iPadApp, HTTPS Safari bridge, install_mac.sh auto-start installer, and GitHub Actions CI workflow.",
      dl_src_l1: "Try immediately via Safari without installing an app",
      dl_src_l2: "Full test suites & shared protocol specs",
      dl_src_l3: "Cloud-build IPA with GitHub Actions (no local Xcode)",
      dl_src_btn: "Download UltraSidecar-complete.zip",

      guide_kicker: "Quick Start",
      guide_title: "Installation Guide",
      guide_desc: "Set up once in a few minutes—subsequent logins and Sidecar connections run seamlessly.",
      tab_ipad: "iPadOS (Sideloadly)",
      tab_mac: "macOS App",
      tab_web: "Zero-Install Safari Web",

      ipad_s1: "<strong>Get Sideloadly:</strong> Download <a href=\"https://sideloadly.io/\" target=\"_blank\" rel=\"noopener\" style=\"color:var(--cyan)\">Sideloadly</a> on macOS (if Gatekeeper prompts on first launch, click <em>Open Anyway</em> in Privacy &amp; Security).",
      ipad_s2: "<strong>Connect &amp; Sign:</strong> Connect your iPad via USB, tap <em>Trust This Computer</em>, drag <code>UltraSidecarCompanion.ipa</code> into Sideloadly, enter your Apple ID, and click <strong>Start</strong>.",
      ipad_s3: "<strong>Trust Profile:</strong> On iPad, open <em>Settings → General → VPN &amp; Device Management</em> to trust your Apple ID, and enable <em>Privacy &amp; Security → Developer Mode</em> if prompted.",
      ipad_s4: "<strong>Launch:</strong> Open UltraSidecar on iPad and grant Local Network, Microphone, and Motion permissions. It connects automatically to the 📡 menu bar icon on your Mac.",

      mac_s1: "<strong>Install:</strong> Unzip <code>UltraSidecar-macOS.zip</code> and move <code>UltraSidecar.app</code> into <code>/Applications</code> (or run <code>./install_mac.sh</code> from the source package to register login LaunchAgents).",
      mac_s2: "<strong>Controls:</strong> Click the <code>📡</code> menu bar icon to toggle auto-arrangement, temporary volume boost/restore, auto-unmute authorization, or restore the previous layout.",
      mac_s3: "<strong>Run Self-Tests from Source:</strong> Verify DSP, vertical fusion, and geometry in Terminal:",

      web_s1: "<strong>Start HTTPS Bridge:</strong> From the extracted source directory, run (zero third-party Python packages required):",
      web_s2: "<strong>Open in iPad Safari:</strong> Visit <code>https://&lt;Mac-LAN-IP&gt;:8443</code> on the same Wi-Fi, trust the local self-signed certificate, and grant mic &amp; motion access.",
      web_s3: "<strong>Note:</strong> iPadOS suspends background Safari while Sidecar occupies the full screen; use the native iPadOS app for automatic background triggering.",

      safety_title: "Safety & Limitations:",
      safety_body:
        "17.8–19.3 kHz may still be faintly audible to younger ears at close range. The native Bonjour + TCP protocol targets trusted personal LANs and does not yet implement device pairing or mutual TLS—avoid public Wi-Fi with auto-arrange enabled. Two horizontal speakers cannot separate elevation alone; top/bottom relies on screen pitch and optional barometer delta.",

      footer_note: "UltraSidecar · Engineering Research Demo · Zero 3rd-Party Dependencies",
      footer_repo: "GitHub Repository",
      footer_ci: "GitHub Actions CI",
      footer_top: "Back to top",
    },
  };

  let currentLang = "zh";

  function applyLang(lang) {
    currentLang = lang;
    document.documentElement.lang = lang === "zh" ? "zh-CN" : "en";
    document.title = i18n[lang].page_title;

    document.querySelectorAll("[data-i18n]").forEach((el) => {
      const key = el.getAttribute("data-i18n");
      if (i18n[lang][key] !== undefined) {
        el.innerHTML = i18n[lang][key];
      }
    });

    document.querySelectorAll(".lang-btn").forEach((btn) => {
      btn.classList.toggle("active", btn.dataset.lang === lang);
    });

    renderSim(activePos, false);
  }

  document.querySelectorAll(".lang-btn").forEach((btn) => {
    btn.addEventListener("click", () => applyLang(btn.dataset.lang));
  });

  // ===== Interactive 4-Way Spatial Simulator =====
  const simData = {
    left: {
      zhPos: "左侧 · 低于 Mac",
      enPos: "Left · Below Mac",
      dt: "-0.34 ms",
      dn: "-16.5",
      path: "-11.8 cm",
      pitch: "+52°",
      alt: "0.00 m",
      origin: "(-1194, 148)",
      conf: "3/3 · 91%",
      tagZh: "左侧 (Δt<0)",
      tagEn: "LEFT (Δt<0)",
    },
    right: {
      zhPos: "右侧 · 低于 Mac",
      enPos: "Right · Below Mac",
      dt: "+0.84 ms",
      dn: "+40.3",
      path: "+28.8 cm",
      pitch: "+48°",
      alt: "-0.02 m",
      origin: "(1470, 148)",
      conf: "3/3 · 94%",
      tagZh: "右侧 (Δt>0)",
      tagEn: "RIGHT (Δt>0)",
    },
    top: {
      zhPos: "正上方 (Top)",
      enPos: "Above (Top)",
      dt: "+0.02 ms",
      dn: "+0.9",
      path: "+0.7 cm",
      pitch: "+8°",
      alt: "+0.34 m",
      origin: "(138, -834)",
      conf: "3/3 · 89%",
      tagZh: "正上方 (高支架)",
      tagEn: "TOP (Stand)",
    },
    bottom: {
      zhPos: "正下方 (Bottom)",
      enPos: "Below (Bottom)",
      dt: "-0.01 ms",
      dn: "-0.5",
      path: "-0.3 cm",
      pitch: "+64°",
      alt: "-0.26 m",
      origin: "(138, 956)",
      conf: "3/3 · 92%",
      tagZh: "正下方 (桌面)",
      tagEn: "BOTTOM (Desk)",
    },
  };

  let activePos = "right";
  const simIpad = document.getElementById("simIpad");
  const simIpadTag = document.getElementById("simIpadTag");
  const waveL = document.getElementById("waveL");
  const waveR = document.getElementById("waveR");

  function fireWaves() {
    if (!waveL || !waveR) return;
    waveL.classList.remove("fire");
    waveR.classList.remove("fire");
    void waveL.offsetWidth;
    waveL.classList.add("fire");
    setTimeout(() => {
      void waveR.offsetWidth;
      waveR.classList.add("fire");
    }, 140);
  }

  function renderSim(pos, animate = true) {
    activePos = pos;
    const d = simData[pos];
    simIpad.className = `sim-ipad pos-${pos}`;
    simIpadTag.textContent = currentLang === "zh" ? d.tagZh : d.tagEn;

    document.getElementById("simValPos").textContent = currentLang === "zh" ? d.zhPos : d.enPos;
    document.getElementById("simValDt").textContent = d.dt;
    document.getElementById("simValDn").textContent = d.dn;
    document.getElementById("simValPath").textContent = d.path;
    document.getElementById("simValPitch").textContent = d.pitch;
    document.getElementById("simValAlt").textContent = d.alt;
    document.getElementById("simValOrigin").textContent = d.origin;
    document.getElementById("simValConf").textContent = d.conf;

    document.querySelectorAll(".pos-btn").forEach((b) => {
      b.classList.toggle("active", b.dataset.pos === pos);
    });

    if (animate) fireWaves();
  }

  document.querySelectorAll(".pos-btn").forEach((btn) => {
    btn.addEventListener("click", () => renderSim(btn.dataset.pos, true));
  });

  // ===== Install Guide Tabs =====
  document.querySelectorAll(".tab-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      const target = btn.dataset.tab;
      document.querySelectorAll(".tab-btn").forEach((b) => b.classList.toggle("active", b === btn));
      document.querySelectorAll(".tab-panel").forEach((p) => {
        p.classList.toggle("active", p.id === `panel-${target}`);
      });
    });
  });

  applyLang("zh");
  setTimeout(fireWaves, 500);
})();
