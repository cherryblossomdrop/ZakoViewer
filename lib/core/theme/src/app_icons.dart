import 'package:fluent_ui/fluent_ui.dart' as fluent_ui;
import 'package:material_ui/material_ui.dart';

import 'app_tokens.dart';
import 'app_visual_style.dart';

/// Style-aware icon set separating Material 3 and WinUI 3 Fluent icons.
@immutable
class AppIconSet {
  const AppIconSet({
    required this.home,
    required this.homeSelected,
    required this.favorites,
    required this.favoritesSelected,
    required this.profile,
    required this.profileSelected,
    required this.search,
    required this.close,
    required this.arrowBack,
    required this.arrowForward,
    required this.arrowUpward,
    required this.chevronDown,
    required this.chevronRight,
    required this.moreVert,
    required this.selectAll,
    required this.deselectAll,
    required this.check,
    required this.add,
    required this.createFolder,
    required this.folder,
    required this.folderOpen,
    required this.edit,
    required this.driveFileMove,
    required this.refresh,
    required this.filter,
    required this.tune,
    required this.sort,
    required this.gridView,
    required this.listView,
    required this.copy,
    required this.paste,
    required this.play,
    required this.pause,
    required this.playOverlay,
    required this.playCircle,
    required this.pauseCircle,
    required this.fullscreen,
    required this.exitFullscreen,
    required this.speed,
    required this.speedTest,
    required this.aspectRatio,
    required this.cdnNode,
    required this.hwDec,
    required this.engine,
    required this.lock,
    required this.unlock,
    required this.brightness,
    required this.volume,
    required this.comment,
    required this.vip,
    required this.externalApp,
    required this.history,
    required this.download,
    required this.watchLater,
    required this.palette,
    required this.themeSystem,
    required this.themeLight,
    required this.themeDark,
    required this.security,
    required this.share,
    required this.storage,
    required this.dataSource,
    required this.backup,
    required this.restore,
    required this.clearCache,
    required this.info,
    required this.codeRepo,
    required this.license,
    required this.log,
    required this.exportFile,
    required this.visibilityOff,
    required this.settings,
    required this.batchSelect,
    required this.addToFavorite,
    required this.videoDetail,
    required this.fileInfo,
    required this.deleteFile,
    required this.warning,
    required this.news,
    required this.newsSelected,
    required this.verified,
    required this.globe,
    required this.screenRotate,
    required this.skipPrevious,
    required this.skipNext,
    required this.downloadOffline,
    required this.downloading,
    required this.downloadDone,
    required this.watchLaterSelected,
    required this.autoUpdate,
    required this.thumbUp,
  });

  final IconData home;
  final IconData homeSelected;
  final IconData favorites;
  final IconData favoritesSelected;
  final IconData profile;
  final IconData profileSelected;
  final IconData search;
  final IconData close;
  final IconData arrowBack;
  final IconData arrowForward;
  final IconData arrowUpward;
  final IconData chevronDown;
  final IconData chevronRight;
  final IconData moreVert;
  final IconData selectAll;
  final IconData deselectAll;
  final IconData check;
  final IconData add;
  final IconData createFolder;
  final IconData folder;
  final IconData folderOpen;
  final IconData edit;
  final IconData driveFileMove;
  final IconData refresh;
  final IconData filter;
  final IconData tune;
  final IconData sort;
  final IconData gridView;
  final IconData listView;
  final IconData copy;
  final IconData paste;
  final IconData play;
  final IconData pause;
  final IconData playOverlay;
  final IconData playCircle;
  final IconData pauseCircle;
  final IconData fullscreen;
  final IconData exitFullscreen;
  final IconData speed;
  final IconData speedTest;
  final IconData aspectRatio;
  final IconData cdnNode;
  final IconData hwDec;
  final IconData engine;
  final IconData lock;
  final IconData unlock;
  final IconData brightness;
  final IconData volume;
  final IconData comment;
  final IconData vip;
  final IconData externalApp;
  final IconData history;
  final IconData download;
  final IconData watchLater;
  final IconData palette;
  final IconData themeSystem;
  final IconData themeLight;
  final IconData themeDark;
  final IconData security;
  final IconData share;
  final IconData storage;
  final IconData dataSource;
  final IconData backup;
  final IconData restore;
  final IconData clearCache;
  final IconData info;
  final IconData codeRepo;
  final IconData license;
  final IconData log;
  final IconData exportFile;
  final IconData visibilityOff;
  final IconData settings;
  final IconData batchSelect;
  final IconData addToFavorite;
  final IconData videoDetail;
  final IconData fileInfo;
  final IconData deleteFile;
  final IconData warning;
  final IconData news;
  final IconData newsSelected;
  final IconData verified;
  final IconData globe;
  final IconData screenRotate;
  final IconData skipPrevious;
  final IconData skipNext;
  final IconData downloadOffline;
  final IconData downloading;
  final IconData downloadDone;
  final IconData watchLaterSelected;
  final IconData autoUpdate;
  final IconData thumbUp;
}

/// Centralized semantic icon tokens; feature code must never import raw icon sets.
abstract final class AppIcons {
  static const IconData windowMinimize = fluent_ui.FluentIcons.chrome_minimize;
  static const IconData windowMaximize = fluent_ui.FluentIcons.square_shape;
  static const IconData windowRestore = fluent_ui.FluentIcons.chrome_restore;
  static const IconData windowClose = fluent_ui.FluentIcons.chrome_close;

  /// Fixed, style-invariant icons for visual style selector options.
  static IconData stylePreviewIcon(AppVisualStyle style) {
    return switch (style) {
      AppVisualStyle.material3 => Icons.auto_awesome_rounded,
      AppVisualStyle.fluentMica => fluent_ui.FluentIcons.stack,
      AppVisualStyle.fluentAcrylic => fluent_ui.FluentIcons.blur,
    };
  }

  static const AppIconSet material = AppIconSet(
    home: Icons.home_outlined,
    homeSelected: Icons.home_rounded,
    favorites: Icons.star_outline_rounded,
    favoritesSelected: Icons.star_rounded,
    profile: Icons.person_outline_rounded,
    profileSelected: Icons.person_rounded,
    search: Icons.search_rounded,
    close: Icons.close_rounded,
    arrowBack: Icons.arrow_back_rounded,
    arrowForward: Icons.arrow_forward_rounded,
    arrowUpward: Icons.arrow_upward_rounded,
    chevronDown: Icons.keyboard_arrow_down_rounded,
    chevronRight: Icons.chevron_right_rounded,
    moreVert: Icons.more_vert_rounded,
    selectAll: Icons.select_all_rounded,
    deselectAll: Icons.deselect_rounded,
    check: Icons.check_rounded,
    add: Icons.add_rounded,
    createFolder: Icons.create_new_folder_outlined,
    folder: Icons.folder_outlined,
    folderOpen: Icons.folder_open_rounded,
    edit: Icons.edit_outlined,
    driveFileMove: Icons.drive_file_move_outlined,
    refresh: Icons.refresh_rounded,
    filter: Icons.tune_rounded,
    tune: Icons.tune_rounded,
    sort: Icons.sort_rounded,
    gridView: Icons.grid_view_rounded,
    listView: Icons.view_agenda_outlined,
    copy: Icons.content_copy_rounded,
    paste: Icons.content_paste_outlined,
    play: Icons.play_arrow_rounded,
    pause: Icons.pause_rounded,
    playOverlay: Icons.play_circle_fill_rounded,
    playCircle: Icons.play_circle_outline_rounded,
    pauseCircle: Icons.pause_circle_outline_rounded,
    fullscreen: Icons.fullscreen_rounded,
    exitFullscreen: Icons.fullscreen_exit_rounded,
    speed: Icons.speed_rounded,
    speedTest: Icons.network_check_rounded,
    aspectRatio: Icons.aspect_ratio_rounded,
    cdnNode: Icons.dns_outlined,
    hwDec: Icons.memory_rounded,
    engine: Icons.memory_rounded,
    lock: Icons.lock_outline_rounded,
    unlock: Icons.lock_open_rounded,
    brightness: Icons.brightness_6_outlined,
    volume: Icons.volume_up_rounded,
    comment: Icons.chat_bubble_outline_rounded,
    vip: Icons.workspace_premium_rounded,
    externalApp: Icons.open_in_new_rounded,
    history: Icons.history_rounded,
    download: Icons.download_outlined,
    watchLater: Icons.watch_later_outlined,
    palette: Icons.palette_outlined,
    themeSystem: Icons.brightness_auto_rounded,
    themeLight: Icons.light_mode_rounded,
    themeDark: Icons.dark_mode_rounded,
    security: Icons.shield_outlined,
    share: Icons.share_outlined,
    storage: Icons.sd_storage_outlined,
    dataSource: Icons.cloud_queue_rounded,
    backup: Icons.backup_outlined,
    restore: Icons.restore_rounded,
    clearCache: Icons.cleaning_services_outlined,
    info: Icons.info_outline_rounded,
    codeRepo: Icons.code_rounded,
    license: Icons.verified_user_outlined,
    log: Icons.terminal_rounded,
    exportFile: Icons.ios_share_rounded,
    visibilityOff: Icons.visibility_off_outlined,
    settings: Icons.settings_outlined,
    batchSelect: Icons.checklist_rounded,
    addToFavorite: Icons.bookmark_add_outlined,
    videoDetail: Icons.info_outline_rounded,
    fileInfo: Icons.description_outlined,
    deleteFile: Icons.delete_outline_rounded,
    warning: Icons.warning_amber_rounded,
    news: Icons.newspaper_outlined,
    newsSelected: Icons.newspaper_rounded,
    verified: Icons.verified_user_outlined,
    globe: Icons.language_rounded,
    screenRotate: Icons.screen_rotation_rounded,
    skipPrevious: Icons.skip_previous_rounded,
    skipNext: Icons.skip_next_rounded,
    downloadOffline: Icons.download_for_offline_outlined,
    downloading: Icons.downloading_rounded,
    downloadDone: Icons.download_for_offline,
    watchLaterSelected: Icons.watch_later_rounded,
    autoUpdate: Icons.autorenew_rounded,
    thumbUp: Icons.thumb_up_outlined,
  );

  static const AppIconSet fluent = AppIconSet(
    home: fluent_ui.FluentIcons.home,
    homeSelected: fluent_ui.FluentIcons.home_solid,
    favorites: fluent_ui.FluentIcons.favorite_star,
    favoritesSelected: fluent_ui.FluentIcons.favorite_star_fill,
    profile: fluent_ui.WindowsIcons.contact,
    profileSelected: fluent_ui.WindowsIcons.contact_solid,
    search: fluent_ui.FluentIcons.search,
    close: fluent_ui.FluentIcons.chrome_close,
    arrowBack: fluent_ui.FluentIcons.chrome_back,
    arrowForward: fluent_ui.FluentIcons.forward,
    arrowUpward: fluent_ui.FluentIcons.up,
    chevronDown: fluent_ui.FluentIcons.chevron_down,
    chevronRight: fluent_ui.FluentIcons.chevron_right,
    moreVert: fluent_ui.FluentIcons.more_vertical,
    selectAll: fluent_ui.FluentIcons.select_all,
    deselectAll: fluent_ui.FluentIcons.clear_selection,
    check: fluent_ui.FluentIcons.check_mark,
    add: fluent_ui.FluentIcons.add,
    createFolder: fluent_ui.FluentIcons.new_folder,
    folder: fluent_ui.FluentIcons.folder_horizontal,
    folderOpen: fluent_ui.FluentIcons.folder_open,
    edit: fluent_ui.FluentIcons.edit,
    driveFileMove: fluent_ui.FluentIcons.move_to_folder,
    refresh: fluent_ui.FluentIcons.refresh,
    filter: fluent_ui.FluentIcons.filter,
    tune: fluent_ui.FluentIcons.equalizer,
    sort: fluent_ui.FluentIcons.sort,
    gridView: fluent_ui.FluentIcons.grid_view_medium,
    listView: fluent_ui.FluentIcons.bulleted_list,
    copy: fluent_ui.FluentIcons.copy,
    paste: fluent_ui.FluentIcons.paste,
    play: fluent_ui.FluentIcons.play,
    pause: fluent_ui.FluentIcons.pause,
    playOverlay: fluent_ui.FluentIcons.play_solid,
    playCircle: fluent_ui.FluentIcons.play,
    pauseCircle: fluent_ui.FluentIcons.circle_pause,
    fullscreen: fluent_ui.FluentIcons.full_screen,
    exitFullscreen: fluent_ui.FluentIcons.back_to_window,
    speed: fluent_ui.FluentIcons.playback_rate1x,
    speedTest: fluent_ui.FluentIcons.speed_high,
    aspectRatio: fluent_ui.FluentIcons.aspect_ratio,
    cdnNode: fluent_ui.FluentIcons.globe,
    hwDec: fluent_ui.FluentIcons.developer_tools,
    engine: fluent_ui.FluentIcons.processing,
    lock: fluent_ui.FluentIcons.lock,
    unlock: fluent_ui.FluentIcons.unlock,
    brightness: fluent_ui.FluentIcons.brightness,
    volume: fluent_ui.FluentIcons.volume3,
    comment: fluent_ui.FluentIcons.chat,
    vip: fluent_ui.FluentIcons.crown,
    externalApp: fluent_ui.FluentIcons.open_in_new_window,
    history: fluent_ui.FluentIcons.history,
    download: fluent_ui.FluentIcons.download,
    watchLater: fluent_ui.FluentIcons.clock,
    palette: fluent_ui.FluentIcons.color,
    themeSystem: fluent_ui.FluentIcons.contrast,
    themeLight: fluent_ui.FluentIcons.sunny,
    themeDark: fluent_ui.FluentIcons.clear_night,
    security: fluent_ui.FluentIcons.shield,
    share: fluent_ui.FluentIcons.share,
    storage: fluent_ui.FluentIcons.hard_drive,
    dataSource: fluent_ui.FluentIcons.cloud_download,
    backup: fluent_ui.FluentIcons.archive,
    restore: fluent_ui.FluentIcons.sync,
    clearCache: fluent_ui.FluentIcons.broom,
    info: fluent_ui.FluentIcons.info,
    codeRepo: fluent_ui.FluentIcons.code,
    license: fluent_ui.FluentIcons.certificate,
    log: fluent_ui.FluentIcons.command_prompt,
    exportFile: fluent_ui.FluentIcons.export,
    visibilityOff: fluent_ui.FluentIcons.hide,
    settings: fluent_ui.FluentIcons.settings,
    batchSelect: fluent_ui.FluentIcons.multi_select,
    addToFavorite: fluent_ui.FluentIcons.add_favorite,
    videoDetail: fluent_ui.FluentIcons.info,
    fileInfo: fluent_ui.FluentIcons.page_list,
    deleteFile: fluent_ui.FluentIcons.delete,
    warning: fluent_ui.FluentIcons.warning,
    news: fluent_ui.FluentIcons.news,
    newsSelected: fluent_ui.FluentIcons.news,
    verified: fluent_ui.FluentIcons.shield_solid,
    globe: fluent_ui.FluentIcons.globe,
    screenRotate: fluent_ui.FluentIcons.orientation,
    skipPrevious: fluent_ui.FluentIcons.previous,
    skipNext: fluent_ui.FluentIcons.next,
    downloadOffline: fluent_ui.FluentIcons.offline_storage,
    downloading: fluent_ui.FluentIcons.sync,
    downloadDone: fluent_ui.FluentIcons.offline_storage_solid,
    watchLaterSelected: fluent_ui.FluentIcons.skype_circle_clock,
    autoUpdate: fluent_ui.FluentIcons.update_restore,
    thumbUp: fluent_ui.FluentIcons.like,
  );

  static AppIconSet forStyle(AppVisualStyle style) {
    return style == AppVisualStyle.material3 ? material : fluent;
  }

  static AppIconSet of(BuildContext context) {
    return forStyle(AppTokens.of(context).visualStyle);
  }
}
