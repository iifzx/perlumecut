import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { settings } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { readPrivacyAccepted } from '../common/Privacy';

const DOMAIN = 0x0000;

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onCreate');
    // r166：界面材质落盘（设置 → 外观）。PersistentStorage 把 AppStorage 的
    // `shellMaterial` 绑到本地 preferences，重启后原样回来；默认「常规」。
    PersistentStorage.persistProp<number>('shellMaterial', 2);
    // 上架合规：首次启动的隐私政策同意状态。未同意前 UiProbe 用整屏浮层挡住界面。
    AppStorage.setOrCreate<string>('privacyAccepted', readPrivacyAccepted(this.context) ? 'true' : 'false');
    // 最近工程卡片（r149）：点卡片里的工程会带 projectPath 拉起本 Ability。
    this.noteProjectFromWant(want);
    // Phase 6 M0：`aa start --ps m0Probe material|plain|custom|close` 驱动原生浮层样机。
    this.noteM0Probe(want);
    // 系统深浅色：UiProbe 开窗前读它，未手选主题时 Slint 窗口跟随系统（r144）。
    this.noteSystemTheme(this.context.config);
    // 系统字体缩放（r145）：同一时刻记下 fontSizeScale，UiProbe 开窗前送进 Slint。
    this.noteSystemFontScale(this.context.config);
    // 自动化夹具（r144）：`aa start ... --ps themeFollowTest 1` 让窗口
    // 忘掉手选主题一次，验证「未手选 → 跟随系统」。
    const follow = want.parameters?.['themeFollowTest'];
    if (follow !== undefined && String(follow) === '1') {
      AppStorage.setOrCreate<boolean>('themeFollowTest', true);
      hilog.info(DOMAIN, 'testTag', '%{public}s', 'theme follow fixture armed');
    }
    // 字体缩放夹具（r145）：`aa start ... --ps fontScaleTest 1.75` 绕过系统
    // 档位上限，验证 Rust 侧 0.5–1.5 的限幅。
    const fontTest = want.parameters?.['fontScaleTest'];
    if (fontTest !== undefined) {
      const value = Number(fontTest);
      if (Number.isFinite(value) && value > 0) {
        AppStorage.setOrCreate<number>('fontScaleTest', value);
        hilog.info(DOMAIN, 'testTag', '%{public}s', `font scale fixture armed: ${value}`);
      }
    }
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onConfigurationUpdate');
    this.noteSystemTheme(newConfig);
    this.noteSystemFontScale(newConfig);
  }

  // 桌面卡片已经在运行时再点一条：onNewWant 把新工程交给页面（r149）。
  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onNewWant');
    this.noteProjectFromWant(want);
    this.noteM0Probe(want);
  }

  // Phase 6 M0：把浮层样机请求转给 UiProbe（和 themeFollowTest 同一手法）。
  private noteM0Probe(want: Want): void {
    const raw = want.parameters?.['m0Probe'];
    if (raw === undefined || raw === null) {
      return;
    }
    const value = String(raw);
    if (value.length === 0) {
      return;
    }
    AppStorage.setOrCreate<string>('m0Probe', value);
    hilog.info(DOMAIN, 'testTag', '%{public}s', `m0 probe requested: ${value}`);
  }

  // 卡片把工程路径放在 want.parameters.projectPath；UiProbe 开窗后消费，
  // 交给 Rust 的 open_project_later（沙箱内路径，不经过文件对话框）。
  private noteProjectFromWant(want: Want): void {
    const raw = want.parameters?.['projectPath'];
    if (raw === undefined || raw === null) {
      return;
    }
    const path = String(raw);
    if (path.length === 0) {
      return;
    }
    AppStorage.setOrCreate<string>('pendingProjectPath', path);
    hilog.info(DOMAIN, 'testTag', '%{public}s', `card asked for project: ${path}`);
  }

  private noteSystemTheme(config: Configuration): void {
    try {
      const dark = config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      AppStorage.setOrCreate<boolean>('systemDark', dark);
      hilog.info(DOMAIN, 'testTag', '%{public}s', `system theme: dark=${dark}`);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to read colorMode. Cause: %{public}s', JSON.stringify(err));
    }
  }

  private noteSystemFontScale(config: Configuration): void {
    try {
      // `Configuration.fontSizeScale` is 1 on this HarmonyOS build even when
      // the system font size is at its largest; the setting the System page
      // writes is readable through `settings.display.FONT_SCALE` (r145).
      let setting = 1;
      try {
        const raw = settings.getValueSync(this.context, settings.display.FONT_SCALE, '1');
        const parsed = Number(raw);
        if (Number.isFinite(parsed) && parsed > 0) {
          setting = parsed;
        }
      } catch (err) {
        hilog.error(DOMAIN, 'testTag', 'Failed to read display.FONT_SCALE. Cause: %{public}s', JSON.stringify(err));
      }
      const configured = config.fontSizeScale ?? 1;
      // A per-app font size, when the system supports one, wins; otherwise
      // the System page's own scale. The Rust side clamps to 0.5–1.5.
      const scale = Math.abs(configured - 1) > 0.001 ? configured : setting;
      AppStorage.setOrCreate<number>('systemFontScale', scale);
      hilog.info(DOMAIN, 'testTag', '%{public}s',
        `system font scale: ${scale} (config=${configured}, setting=${setting})`);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to read fontSizeScale. Cause: %{public}s', JSON.stringify(err));
    }
  }

  onDestroy(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // Main window is created, set main page for this ability
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageCreate');

    // M0 探针轮：入口临时切到 pages/UiProbe（官方 Slint 前端验证）；M1 换回消费级入口。
    windowStage.loadContent('pages/UiProbe', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'testTag', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, 'testTag', 'Succeeded in loading the content.');
    });

    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to set colorMode. Cause: %{public}s', JSON.stringify(err));
    }

    // M0 探针：XComponent 要吃到整块 2880×1920，先按官方设计密度 1.816 换 1586×1057vp。
    try {
      const mainWindow = windowStage.getMainWindowSync();
      mainWindow.setWindowLayoutFullScreen(true);
      // r166：状态栏回来了（图五要求）。仍然保持「全屏布局」，内容画到状态栏
      // 底下，再靠避让区把顶栏推下来——这才是鸿蒙的沉浸式，而不是把状态栏
      // 挡住。导航条继续隐藏（平板横屏用不着）。
      mainWindow.setWindowSystemBarEnable(['status']);
      // 状态栏图标颜色：浅色界面用深色字，深色界面用白字。主题在 Rust 里，
      // 这里先按系统当前深浅给一版，之后 UiProbe 每次主题变化会再调
      // `applyStatusBarTone` 覆写。
      this.applyStatusBarTone(mainWindow, 'dark');
      hilog.info(DOMAIN, 'testTag', 'full screen layout enabled, status bar shown');
      // 刘海/挖孔（r151）：全屏后读一次避让区，并跟着窗口变化更新。
      this.noteSafeArea(mainWindow);
      mainWindow.on('avoidAreaChange', () => this.noteSafeArea(mainWindow));
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to enable full screen. Cause: %{public}s', JSON.stringify(err));
    }
  }

  /// 状态栏图标色（r166）：'dark' 界面 → 白字；'light' 界面 → 深色字。
  /// UiProbe 在主题快照变化时调它，保证深浅切换后状态栏仍然可读。
  applyStatusBarTone(win: window.Window, tone: string): void {
    try {
      const dark = tone === 'dark';
      win.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        statusBarContentColor: dark ? '#FFFFFFFF' : '#FF1A1A1C',
        navigationBarColor: '#00000000',
        navigationBarContentColor: dark ? '#FFFFFFFF' : '#FF1A1A1C'
      });
      hilog.info(DOMAIN, 'testTag', '%{public}s', `status bar tone ${tone}`);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to set system bar properties. Cause: %{public}s', JSON.stringify(err));
    }
  }

  // 把窗口避让区的顶部高度（物理 px）放进 AppStorage。UiProbe 开窗前把它交给
  // Slint 根组件；无刘海设备读到 0，界面布局与之前一致（r151）。
  // r152：连同刘海的横向位置与宽度一起送上——标题栏靠它把项目名挪到刘海
  // 左边或右边，而不是把整个界面往下顶。
  private noteSafeArea(win: window.Window): void {
    try {
      let top = 0;
      let left = 0;
      let width = 0;
      try {
        const cutout = win.getWindowAvoidAreaIgnoringVisibility(window.AvoidAreaType.TYPE_CUTOUT);
        top = cutout.topRect.height;
        left = cutout.topRect.left;
        width = cutout.topRect.width;
      } catch (err) {
        const cutout = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
        top = cutout.topRect.height;
        left = cutout.topRect.left;
        width = cutout.topRect.width;
      }
      if (!(top > 0)) {
        // r166：状态栏现在可见了，避让区顶部就是状态栏（+ 挖孔）的高度，
        // 不再按「≤ 24vp 才当挖孔」过滤——那套是状态栏隐藏时的权宜。
        // 但 TYPE_SYSTEM 的 topRect 是**整条状态栏**，不是挖孔：横向位置和
        // 宽度不能当刘海几何用，否则 Slint 标题条会在中间画出一块假的挖孔
        // 占位（r166 真机看到项目名左边那坨灰块）。
        const system = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
        top = system.topRect.height;
        left = 0;
        width = 0;
      }
      const px = Math.max(0, Math.round(top));
      const notchLeft = Math.max(0, Math.round(left));
      const notchWidth = Math.max(0, Math.round(width));
      AppStorage.setOrCreate<number>('safeAreaTopPx', px);
      AppStorage.setOrCreate<number>('safeAreaNotchLeftPx', notchLeft);
      AppStorage.setOrCreate<number>('safeAreaNotchWidthPx', notchWidth);
      hilog.info(DOMAIN, 'testTag', '%{public}s', `safe area top: ${px}px, cutout ${notchLeft}+${notchWidth}px`);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to read avoid area. Cause: %{public}s', JSON.stringify(err));
    }
  }

  onWindowStageDestroy(): void {
    // Main window is destroyed, release UI related resources
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    // Ability has brought to foreground
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onForeground');
    // The System page can change the font size while this app is in the
    // background without a configuration update reaching it; re-read on the
    // way back so the interface follows (r145).
    this.noteSystemFontScale(this.context.config);
  }

  onBackground(): void {
    // Ability has back to background
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
  }
}