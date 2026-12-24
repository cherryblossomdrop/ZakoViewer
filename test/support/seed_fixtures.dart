import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:zako_viewer/data/models/models_api.dart';
import 'package:zako_viewer/data/repositories/repositories_api.dart';

/// Shared offline test fixtures moved out of `lib/` so production remains a
/// pure empty-shell host with zero hardcoded mock catalog/library data.
List<Override> seedRepositoryOverrides() => [
  catalogRepositoryProvider.overrideWithValue(
    InMemoryCatalogRepository(seed: kSeedVideos),
  ),
  favoritesRepositoryProvider.overrideWithValue(
    InMemoryFavoritesRepository(
      seedFolders: kSeedFavoriteFolders,
      seedItems: kSeedFavoriteItems,
    ),
  ),
  downloadsRepositoryProvider.overrideWithValue(
    InMemoryDownloadsRepository(seedTasks: kSeedDownloadTasks),
  ),
  historyRepositoryProvider.overrideWithValue(
    InMemoryHistoryRepository(
      seedEntries: kSeedHistoryEntries,
      seedWatchLaterIds: kSeedWatchLaterIds,
      seedSearchHistory: kSeedSearchHistory,
    ),
  ),
];

const List<String> kSeedWatchLaterIds = ['v02', 'v06', 'v10'];

const List<String> kSeedSearchHistory = ['WinUI 3', 'Zygote', '莫奈取色', 'libmpv'];

const List<VideoItem> kSeedVideos = [
  VideoItem(
    id: 'v01',
    title: 'WinUI 3 原生 Mica 与亚克力合成体验演示',
    subtitle: 'ZakoLab',
    badges: ['12.4万', '1080P'],
    publishDate: '2026-11-24',
    duration: '08:42',
    accessLock: MediaAccessLock(
      badge: '受限',
      title: '当前内容暂不可播放',
      subtitle: '请稍后重试或检查访问权限',
    ),
    posterSeed: 0,
    sections: [
      DetailMetricsSection(
        items: [
          DetailMetricItem(icon: 'view', label: '观看', value: '12.4万'),
          DetailMetricItem(icon: 'code', label: '编号', value: 'ZK-2026-001'),
        ],
      ),
      DetailChipsSection(
        title: '标签',
        items: [
          DetailChipItem(label: 'WinUI 3', kind: 'tag', value: 'winui3'),
          DetailChipItem(label: 'Mica', kind: 'tag', value: 'mica'),
        ],
      ),
      DetailCommentsSection(title: '评论', totalCount: 2),
    ],),
  VideoItem(
    id: 'v02',
    title: 'Android 12+ 莫奈动态取色与低饱和材质适配',
    subtitle: 'MaterialStudio',
    badges: ['9.1万', '1080P'],
    publishDate: '2026-11-23',
    duration: '12:15',
    posterSeed: 1,
    sections: [DetailCommentsSection(title: '评论', totalCount: 1)],),
  VideoItem(
    id: 'v03',
    title: '自适应断点布局：Compact / Medium / Expanded',
    subtitle: 'LayoutWorks',
    badges: ['8.7万', '720P'],
    publishDate: '2026-11-22',
    duration: '05:30',
    posterSeed: 2,),
  VideoItem(
    id: 'v04',
    title: 'Zygote 全局操作菜单与四字对齐弹窗基座',
    subtitle: 'DesignOps',
    badges: ['15.2万', '1440P'],
    publishDate: '2026-11-21',
    duration: '14:08',
    accessLock: MediaAccessLock(badge: '受限', title: '当前内容暂不可播放'),
    posterSeed: 3,),
  VideoItem(
    id: 'v05',
    title: 'Windows 便携零残留：./data 目录隔离架构',
    subtitle: 'CoreSystems',
    badges: ['6.8万', '1080P'],
    publishDate: '2026-11-20',
    duration: '09:51',
    posterSeed: 4,),
  VideoItem(
    id: 'v06',
    title: 'Riverpod 单向状态流与 GoRouter 状态保活',
    subtitle: 'StateArch',
    badges: ['11.3万', '1080P'],
    publishDate: '2026-11-19',
    duration: '16:24',
    posterSeed: 0,),
  VideoItem(
    id: 'v07',
    title: '高帧率列表滚动与 GPU 亚克力合成性能边界',
    subtitle: 'RenderPerf',
    badges: ['7.4万', '1080P'],
    publishDate: '2026-11-18',
    duration: '07:19',
    posterSeed: 1,),
  VideoItem(
    id: 'v08',
    title: '跨平台无边框自定义标题栏与窗口缩放控制',
    subtitle: 'DesktopShell',
    badges: ['10.6万', '1440P'],
    publishDate: '2026-11-17',
    duration: '11:03',
    accessLock: MediaAccessLock(badge: '受限', title: '当前内容暂不可播放'),
    posterSeed: 2,),
  VideoItem(
    id: 'v09',
    title: 'MD3 Expressive 分段圆角卡片与排版规范',
    subtitle: 'VisualCraft',
    badges: ['5.9万', '720P'],
    publishDate: '2026-11-16',
    duration: '04:47',
    posterSeed: 3,),
  VideoItem(
    id: 'v10',
    title: '多节点并发分片与流媒体代理架构预研',
    subtitle: 'AsyncKit',
    badges: ['13.8万', '2160P'],
    publishDate: '2026-11-15',
    duration: '19:10',
    accessLock: MediaAccessLock(badge: '受限', title: '当前内容暂不可播放'),
    posterSeed: 4,),
  VideoItem(
    id: 'v11',
    title: 'libmpv 硬解管线与 10-bit 色彩空间直通实践',
    subtitle: 'MediaCore',
    badges: ['9.5万', '1440P'],
    publishDate: '2026-11-14',
    duration: '13:36',
    posterSeed: 0,),
  VideoItem(
    id: 'v12',
    title: '汉字诗词编码与 Room v4 备份兼容方案',
    subtitle: 'ProtocolLab',
    badges: ['8.2万', '1080P'],
    publishDate: '2026-11-12',
    duration: '10:22',
    posterSeed: 1,),
];

const List<FavoriteFolder> kSeedFavoriteFolders = [
  FavoriteFolder(
    id: 'root',
    parentId: null,
    name: '全部收藏',
    createdAt: '2026-11-01',
  ),
  FavoriteFolder(
    id: 'design_showcase',
    parentId: 'root',
    name: '设计精选',
    createdAt: '2026-11-10',
  ),
  FavoriteFolder(
    id: 'favorites_2026',
    parentId: 'root',
    name: '2026 技术归档',
    createdAt: '2026-11-15',
  ),
  FavoriteFolder(
    id: 'music_pv',
    parentId: 'favorites_2026',
    name: '音乐与 PV',
    createdAt: '2026-11-18',
  ),
];

const List<FavoriteVideo> kSeedFavoriteItems = [
  FavoriteVideo(
    id: 'fav_01',
    folderId: 'root',
    videoId: 'v01',
    customTitle: 'WinUI 3 原生 Mica 与亚克力合成体验演示',
    addedAt: '2026-11-24',
  ),
  FavoriteVideo(
    id: 'fav_02',
    folderId: 'root',
    videoId: 'v03',
    customTitle: '自适应断点布局：Compact / Medium / Expanded',
    addedAt: '2026-11-22',
  ),
  FavoriteVideo(
    id: 'fav_03',
    folderId: 'design_showcase',
    videoId: 'v04',
    customTitle: 'Zygote 全局操作菜单与四字对齐弹窗基座',
    addedAt: '2026-11-21',
  ),
  FavoriteVideo(
    id: 'fav_04',
    folderId: 'favorites_2026',
    videoId: 'v05',
    customTitle: 'Windows 便携零残留：./data 目录隔离架构',
    addedAt: '2026-11-20',
  ),
  FavoriteVideo(
    id: 'fav_05',
    folderId: 'music_pv',
    videoId: 'v09',
    customTitle: 'MD3 Expressive 分段圆角卡片与排版规范',
    addedAt: '2026-11-18',
  ),
];

const List<DownloadTask> kSeedDownloadTasks = [
  DownloadTask(
    videoId: 'v01',
    title: 'WinUI 3 原生 Mica 与亚克力合成体验演示',
    duration: '08:42',
    sizeLabel: '184 MB',
    savePath: './data/cache/downloads/ZK-2026-001.mp4',
    resolution: '1080P',
    progress: 1.0,
    speedLabel: '已完成',
    isCompleted: true,
    isPaused: false,
    posterSeed: 0,
  ),
  DownloadTask(
    videoId: 'v03',
    title: '自适应断点布局：Compact / Medium / Expanded',
    duration: '05:30',
    sizeLabel: '96 MB',
    savePath: './data/cache/downloads/ZK-2026-003.mp4',
    resolution: '720P',
    progress: 1.0,
    speedLabel: '已完成',
    isCompleted: true,
    isPaused: false,
    posterSeed: 2,
  ),
  DownloadTask(
    videoId: 'v05',
    title: 'Windows 便携零残留：./data 目录隔离架构',
    duration: '09:51',
    sizeLabel: '148 MB',
    savePath: './data/cache/downloads/ZK-2026-005.mp4',
    resolution: '1080P',
    progress: 1.0,
    speedLabel: '已完成',
    isCompleted: true,
    isPaused: false,
    posterSeed: 4,
  ),
  DownloadTask(
    videoId: 'v09',
    title: 'MD3 Expressive 分段圆角卡片与排版规范',
    duration: '04:47',
    sizeLabel: '74 MB',
    savePath: './data/cache/downloads/ZK-2026-009.mp4',
    resolution: '720P',
    progress: 1.0,
    speedLabel: '已完成',
    isCompleted: true,
    isPaused: false,
    posterSeed: 3,
  ),
  DownloadTask(
    videoId: 'v04',
    title: 'Zygote 全局操作菜单与四字对齐弹窗基座',
    duration: '14:08',
    sizeLabel: '212 MB / 312 MB',
    savePath: './data/cache/downloads/ZK-2026-004.mp4.part',
    resolution: '1440P',
    progress: 0.68,
    speedLabel: '6.4 MB/s',
    isCompleted: false,
    isPaused: false,
    posterSeed: 3,
  ),
  DownloadTask(
    videoId: 'v08',
    title: '跨平台无边框自定义标题栏与窗口缩放控制',
    duration: '11:03',
    sizeLabel: '94 MB / 215 MB',
    savePath: './data/cache/downloads/ZK-2026-008.mp4.part',
    resolution: '1440P',
    progress: 0.44,
    speedLabel: '已暂停',
    isCompleted: false,
    isPaused: true,
    posterSeed: 2,
  ),
  DownloadTask(
    videoId: 'v10',
    title: '多节点并发分片与流媒体代理架构预研',
    duration: '19:10',
    sizeLabel: '128 MB / 512 MB',
    savePath: './data/cache/downloads/ZK-2026-010.mp4.part',
    resolution: '2160P',
    progress: 0.25,
    speedLabel: '9.1 MB/s',
    isCompleted: false,
    isPaused: false,
    posterSeed: 4,
  ),
];

const List<WatchHistoryEntry> kSeedHistoryEntries = [
  WatchHistoryEntry(
    videoId: 'v01',
    title: 'WinUI 3 原生 Mica 与亚克力合成体验演示',
    duration: '08:42',
    progressLabel: '05:18',
    dayBucket: '今天',
    watchedAt: '今天 14:20',
    posterSeed: 0,
  ),
  WatchHistoryEntry(
    videoId: 'v04',
    title: 'Zygote 全局操作菜单与四字对齐弹窗基座',
    duration: '14:08',
    progressLabel: '09:42',
    dayBucket: '今天',
    watchedAt: '今天 11:05',
    posterSeed: 3,
  ),
  WatchHistoryEntry(
    videoId: 'v02',
    title: 'Android 12+ 莫奈动态取色与低饱和材质适配',
    duration: '12:15',
    progressLabel: '12:15',
    dayBucket: '昨天',
    watchedAt: '昨天 22:30',
    posterSeed: 1,
  ),
  WatchHistoryEntry(
    videoId: 'v07',
    title: '高帧率列表滚动与 GPU 亚克力合成性能边界',
    duration: '07:19',
    progressLabel: '03:45',
    dayBucket: '昨天',
    watchedAt: '昨天 19:14',
    posterSeed: 1,
  ),
  WatchHistoryEntry(
    videoId: 'v11',
    title: 'libmpv 硬解管线与 10-bit 色彩空间直通实践',
    duration: '13:36',
    progressLabel: '06:10',
    dayBucket: '更早',
    watchedAt: '11-20 20:08',
    posterSeed: 0,
  ),
];
