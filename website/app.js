(() => {
  // ===== Bilingual Dictionary (ZH / EN) =====
  const i18n = {
    zh: {
      page_title: "UltraSidecar — 零硬件超声波随航自动排屏",
      nav_overview: "概览",
      nav_demo: "交互演示",
      nav_tech: "核心原理",
      nav_brand: "App 封面",
      nav_downloads: "下载",
      nav_guide: "安装指南",
      nav_dl_btn: "立即下载",

      hero_eyebrow: "Apple Silicon MacBook + iPad · 零额外硬件",
      hero_title_1: "放下 iPad，",
      hero_title_2: "随航自动归位。",
      hero_subtitle:
        "利用 MacBook 内建双扬声器发射 17.8–19.3 kHz 时分复用（TDM）超声波 Chirp，结合 iPad 陀螺仪搬动触发与气压计倾角融合，自动识别左、右、正上、正下方位并实时排列随航屏幕。",
      hero_cta_mac: "下载 macOS 版",
      hero_cta_ipad: "下载 iPadOS (.ipa)",
      hero_cta_github: "GitHub 源码",
      pill_1: "17.8–19.3 kHz TDM",
      pill_2: "免跨设备时钟同步",
      pill_3: "Swift 6 零第三方依赖",
      pill_4: "左 / 右 / 上 / 下四向排屏",
      cover_badge_sub: "macOS 菜单栏宿主 · iPadOS 后台伴侣",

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
      t1_title: "同频 TDM 超声波发射",
      t1_desc:
        "实测发现 iPad 麦克风在 >19.5 kHz 衰减显著。左声道在 t=0、右声道在同一 DAC 时钟下精确滞后 +100 ms 发射相同的 17.8–19.3 kHz 线性调频信号，彻底消除跨设备时钟同步与频响不对称。",
      t2_title: "vDSP 首达峰匹配滤波",
      t2_desc:
        "macOS 端用 Accelerate/vDSP 执行单次 FFT 解析包络匹配滤波（Hamming 参考窗抑制旁瓣），取物理窗口内首达峰做抛物线亚采样插值，抗桌面/墙面多径反射，且要求 ≥2/3 脉冲一致才排屏。",
      t3_title: "IMU 触发与上下高低融合",
      t3_desc:
        "25 Hz 纯陀螺仪/加速度计状态机（避开 Mac 扬声器与磁吸壳磁场干扰）只在「拿起 → 移动 → 放稳」后唤醒测位；居中时结合重力倾角 pitchDeg 与 CMAltimeter 气压变化 Δh 区分上方与下方。",
      diag_title: "TDM 单 DAC 立体声发射时序（每轮 3 组脉冲，约 645 ms）",
      diag_left: "左声道 (17.8–19.3 kHz)",
      diag_right: "右声道 (延迟 +100 ms)",
      diag_gap: "测量窗口 1.20 s",

      brand_kicker: "Visual Identity",
      brand_title: "App 图标与封面设计",
      brand_desc: "采用午夜深空蓝与电光青/靛紫/翡翠绿声波配色，以极简铝制双屏剪影与连续流光壁纸直观传达「超声测向 · 自动随航排屏」。",
      icon_meta: "App Icon · 1024 × 1024 PNG / SVG（适配 macOS & iPadOS）",
      cover_meta: "Hero Cover · 1920 × 1080 (16:9) PNG / SVG",
      dl_png: "下载 PNG",
      dl_svg: "下载 SVG",

      metrics_1: "macOS 自动化自测通过",
      metrics_2: "iPadOS IMU 状态机测试通过",
      metrics_3: "合成信号亚采样误差（采样点）",
      metrics_4: "第三方依赖（纯原生 Apple 框架）",

      dl_kicker: "Downloads · v1.0.0",
      dl_title: "下载 UltraSidecar",
      dl_desc: "提供 macOS 原生应用包、云端编译的 iPadOS <code>.ipa</code>（可用 Sideloadly 免费签名）以及完整源码包。",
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
      dl_src_title: "完整源码与免安装网页版",
      dl_src_desc: "包含 MacApp、iPadApp、HTTPS Safari 桥接端、install_mac.sh 一键安装脚本与 GitHub Actions CI。",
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

      footer_note: "UltraSidecar · 开源实验性工程演示 · 零第三方依赖",
      footer_repo: "GitHub 仓库",
      footer_ci: "Actions 云端打包",
      footer_top: "回到顶部",
    },
    en: {
      page_title: "UltraSidecar — Zero-Hardware Ultrasonic Positioning for Sidecar",
      nav_overview: "Overview",
      nav_demo: "Live Demo",
      nav_tech: "How It Works",
      nav_brand: "App Cover",
      nav_downloads: "Downloads",
      nav_guide: "Install Guide",
      nav_dl_btn: "Download",

      hero_eyebrow: "Apple Silicon MacBook + iPad · Zero Extra Hardware",
      hero_title_1: "Place Your iPad.",
      hero_title_2: "Sidecar Snaps Into Place.",
      hero_subtitle:
        "Emits 17.8–19.3 kHz time-division multiplexed (TDM) ultrasonic chirps from the MacBook's stereo speakers, fused with iPad gyro motion triggering and barometer/tilt sensing to detect left, right, above, or below—and automatically arrange Sidecar displays.",
      hero_cta_mac: "Download for macOS",
      hero_cta_ipad: "Download iPadOS (.ipa)",
      hero_cta_github: "GitHub Source",
      pill_1: "17.8–19.3 kHz TDM",
      pill_2: "No Cross-Device Clock Sync",
      pill_3: "Swift 6 · 0 Dependencies",
      pill_4: "Left / Right / Top / Bottom",
      cover_badge_sub: "macOS Menu Bar Host · iPadOS Companion",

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
