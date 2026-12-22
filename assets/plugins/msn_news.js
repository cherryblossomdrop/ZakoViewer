/* @zako-manifest {
  "id": "msn_news",
  "name": "MSN 资讯",
  "version": "1.0.1",
  "author": "ZakoViewer",
  "description": "MSN 中文资讯流与正文阅读默认插件（可禁用或彻底删除）",
  "contentType": "article",
  "contentRating": "sfw",
  "apiVersion": 1,
  "allowedDomains": [
    "assets.msn.com",
    "assets.msn.cn",
    "api.msn.com",
    "img-s-msn-com.akamaized.net"
  ],
  "permissions": ["network"]
} */
(function () {
  "use strict";

  const FEED_URL =
    "https://assets.msn.com/service/news/feed/pages/weblayout?apikey=0QfOX3Vn51YCzitbLaRkTTBadtWpgTN8NZLW0C1SEM&cm=zh-cn&it=web";

  const CATEGORIES = [
    { id: "要闻", label: "要闻" },
    { id: "科技", label: "科技" },
    { id: "财经", label: "财经" },
    { id: "生活", label: "生活" }
  ];

  const SEED_ARTICLES = [
    {
      id: "msn_seed_01",
      title: "多地加快城市慢行绿道建设，串联公园商圈打造15分钟便民生活圈",
      summary: "今年以来，多个重点城市推进滨水绿道与社区微空间连通工程，打通断头路并增设无障碍接驳驿站，提升市民日常通勤与休闲品质。",
      providerName: "新华每日电讯",
      publishDate: "2026-11-26",
      readTimeMin: 4,
      category: "要闻",
      posterSeed: 1,
      paragraphs: [
        "清晨七点半，沿着焕新贯通的滨河慢行绿道骑行上班，已经成为不少城市居民的新日常。今年以来，各地住建与园林部门协同推进绿道网络加密工程，将原本分散的城市公园、地铁站点与老旧小区有机串联。",
        "在建设标准上，新一批慢行廊道普遍采用透水彩色沥青与人车分流设计，并在沿线每隔八百米设置一处集成直饮水、自助充电与应急医疗箱的社区驿站。针对老年人群体和推车家庭，重要跨河桥梁同步加装了缓坡道和防滑扶手。",
        "城市规划专家指出，慢行系统不仅是一条休闲风景线，更是完善“15分钟便民生活圈”的重要脉络。通过打通街区内部的微循环，沿线菜市场、社区食堂与文化活动中心的步行可达率显著提升。",
        "下一步，多地还将结合智慧路灯与电子导览牌，动态发布沿线花期、空气质量及公共停车位信息，让城市绿色公共空间持续释放民生温度。"
      ]
    },
    {
      id: "msn_seed_02",
      title: "长三角区域政务服务“跨省通办”再扩容，高频事项实现全程网办",
      summary: "随着统一身份认证与电子证照互认体系进一步深化，户籍迁移、医保转移接续及企业跨区登记等数十项服务办理时限压缩一半以上。",
      providerName: "澎湃新闻",
      publishDate: "2026-11-25",
      readTimeMin: 3,
      category: "要闻",
      posterSeed: 2,
      paragraphs: [
        "跨区域工作和生活的群众，在办理社保关系转移、公积金提取和不动产查询时，正告别“多地跑、折返跑”。近期，长三角政务服务协同平台再度上线一批高频“跨省通办”事项，累计覆盖个人与法人服务超过两百项。",
        "依托一体化数据共享枢纽，不同省市之间的营业执照、结婚证、职业资格证书等电子证照实现实时核验与自动回填。申请人在手机端通过手机端人脸识别后，系统即可自动流转至原籍地或受理地后台并行审批。",
        "对于不熟悉线上操作的老年人，线下政务大厅专窗配备了“远程帮办”视频终端，由异地审批专员与本地导办员联合指导，确保政策红利惠及每一位办事群众。"
      ]
    },
    {
      id: "msn_seed_03",
      title: "秋冬季农产品产销对接会全面启动，冷链物流助力特色鲜果直达餐桌",
      summary: "全国多地农产品主产区借助直采直供与产地预冷技术，缩短生鲜流通中间环节，既稳定了城市“菜篮子”，也带动农户持续增收。",
      providerName: "央视新闻客户端",
      publishDate: "2026-11-23",
      readTimeMin: 4,
      category: "要闻",
      posterSeed: 3,
      paragraphs: [
        "眼下正值晚熟柑橘、苹果及北方设施蔬菜集中上市的季节。在多地举办的产销对接专场上，大型商超、生鲜电商与合作社直接签约，减少传统多层批发带来的损耗与加价。",
        "近年来，田间地头“最先一公里”预冷保鲜设施加速普及。果蔬采摘后两小时内即可进入移动冷库降温锁鲜，随后通过干线冷链专车直发一二线城市前置仓，整体损耗率较三年前下降近十个百分点。",
        "农业农村部门相关负责人表示，未来将继续推动地理标志农产品标准化分级包装，帮助优质区域公用品牌拓宽稳定销路。"
      ]
    },
    {
      id: "msn_seed_04",
      title: "国产大模型推理成本持续下探，多模态算力基础设施迈向精细化调度",
      summary: "随着量化压缩与异构集群协同调度技术成熟，端侧与云端混合推理架构正在加速落地办公协作、工业质检与科研辅助场景。",
      providerName: "36氪",
      publishDate: "2026-11-26",
      readTimeMin: 5,
      category: "科技",
      posterSeed: 4,
      paragraphs: [
        "过去一年里，大模型产业的竞争焦点正从单一参数规模转向“单位 Token 推理效率”。多家基础模型团队通过混合专家架构（MoE）与低比特量化技术，使同等精度下的推理算力消耗降低了约六成。",
        "在算力底座层面，新建智算中心更加注重风液混合散热与动态负载均衡。通过将长文本预填充阶段与低延迟解码阶段拆分布局在不同特性的加速卡池中，数据中心整体资源利用率突破了原有瓶颈。",
        "与此同时，轻量级端侧模型开始在笔记本电脑与移动终端本地运行，能够在离线状态下完成文档摘要、本地知识库检索及实时字幕转写，兼顾了响应速度与隐私安全。",
        "业内分析人士认为，当推理成本降到企业日常 IT 支出的可承受区间后，垂直行业应用将迎来真正意义上的规模化爆发。"
      ]
    },
    {
      id: "msn_seed_05",
      title: "我国商业航天高频发射稳步推进，可重复使用火箭完成关键着陆验证",
      summary: "多家商业航天企业公布下一代液氧甲烷运载火箭研发进度，一子级垂直回收与发动机多次起动技术取得阶段性突破。",
      providerName: "科技日报",
      publishDate: "2026-11-24",
      readTimeMin: 4,
      category: "科技",
      posterSeed: 5,
      paragraphs: [
        "随着低轨卫星互联网组网需求持续攀升，高可靠、低成本的商业运载能力成为航天产业链的关键环节。近日，国内研发的新型液氧甲烷可复用试验箭圆满完成高空悬停与精准着陆测试。",
        "相比传统燃料，液氧甲烷具有积碳少、易清洗、维护周期短的天然优势，更加适合一子级回收后的快速复用整备。科研团队在此次试验中重点验证了栅格舵气动控制与变推力发动机深度节流能力。",
        "与此同时，商业航天发射工位与测控服务体系也在同步扩容。专用商业发射场具备多型号兼容能力，可将单次发射准备周期压缩至两周以内。",
        "专家表示，火箭复用技术的成熟将显著降低每公斤载荷入轨费用，为空间科学实验、遥感监测及深空探测打开更广阔的空间。"
      ]
    },
    {
      id: "msn_seed_06",
      title: "新一代开源桌面内核与跨端渲染框架兴起，助力原生级应用高效迭代",
      summary: "工程团队通过声明式 UI 与异步 Isolate 任务调度，在保持低内存占用的同时实现高帧率动效与跨平台一致交互体验。",
      providerName: "开源中国",
      publishDate: "2026-11-21",
      readTimeMin: 4,
      category: "科技",
      posterSeed: 6,
      paragraphs: [
        "在桌面端与移动端融合趋势下，开发者愈发重视跨平台框架在原生渲染性能与系统质感还原上的表现。新一代图形渲染引擎通过预编译着色器管线，显著减少了复杂过渡动画中的掉帧现象。",
        "为避免数据解析与压缩等计算密集型任务阻塞主线程，越来越多跨端应用将网络反序列化与本地数据库索引构建剥离至独立工作线程或 Isolate 中执行，确保列表快速滑动时依然保持跟手顺滑。",
        "在设计体系方面，响应窗口尺寸变化的自适应布局与随系统主题实时联动的材质 Token，正成为提升跨设备用户体验一致性的标准实践。"
      ]
    },
    {
      id: "msn_seed_07",
      title: "新能源汽车出口延续高增长态势，海外本土化供应链布局加速成型",
      summary: "最新行业统计显示，我国新能源汽车出口结构持续向高附加值智能化车型升级，欧洲、东南亚及拉美市场需求稳步扩大。",
      providerName: "第一财经",
      publishDate: "2026-11-26",
      readTimeMin: 5,
      category: "财经",
      posterSeed: 7,
      paragraphs: [
        "中国汽车工业协会最新发布的月度产销数据显示，今年前十个月我国新能源汽车出口量保持两位数稳健增长，其中插电式混动车型在海外新兴市场增速尤为亮眼。",
        "与早期的整车贸易出海不同，头部车企与动力电池企业正加速推进“研产销服”一体化本土布局。在泰国、匈牙利及巴西等地，多家零部件配套厂相继投产，有效缩短了整车交付半径并降低了海运关税波动风险。",
        "值得注意的是，海外消费者对智能座舱语音交互及高阶辅助驾驶功能的认可度持续提升，推动中国汽车品牌平均单车出口均价稳步上移。",
        "金融机构研报指出，完善海外售后维修网络与充电生态合作，将是下一阶段决定车企海外市场留存率的核心竞争力。"
      ]
    },
    {
      id: "msn_seed_08",
      title: "全球主要央行释放审慎货币政策信号，债市与黄金资产配置热度不减",
      summary: "在通胀回落节奏存在差异的背景下，市场机构普遍关注利率路径预期变化，多元化低波动资产配置策略受到稳健投资者青睐。",
      providerName: "财新网",
      publishDate: "2026-11-24",
      readTimeMin: 4,
      category: "财经",
      posterSeed: 8,
      paragraphs: [
        "本周全球金融市场焦点集中在主要经济体央行的议息会议纪要及最新通胀数据上。多位决策官员在公开表态中强调，后续利率调整将高度依赖就业与核心服务价格的持续改善情况。",
        "受利率预期反复调整影响，十年期美债收益率近期维持区间震荡，跨境资金在权益与固定收益资产之间的再平衡节奏明显加快。",
        "财富管理机构建议，普通投资者在当前宏观环境下宜保持资产组合的分散度，合理搭配短期国债、高股息红利资产与抗通胀标的，避免在单边行情预测中过度加杠杆。"
      ]
    },
    {
      id: "msn_seed_09",
      title: "绿色消费券与以旧换新政策协同发力，家电家装市场迎新一轮升级潮",
      summary: "一级能效智能家电销量占比明显上升，嵌入式厨房电器与适老化家居改造成为四季度消费市场增长亮点。",
      providerName: "经济日报",
      publishDate: "2026-11-19",
      readTimeMin: 3,
      category: "财经",
      posterSeed: 9,
      paragraphs: [
        "在消费品以旧换新补贴与平台立减双重优惠带动下，全国重点零售企业绿色智能家电销售额同比保持较快增长。其中，一级能效空调、洗烘一体机及节能冰箱最受家庭消费者欢迎。",
        "线下卖场普遍推出了“拆旧送新一步到位”服务，消费者在线下单后，配送工程师可同步完成旧机拆解回收与新机安装调试，大幅降低了换新门槛。",
        "此外，围绕家庭局部空间改造的适老化卫浴、防滑地板与智能照明产品订单量稳步增长，反映出居民消费正从“有没有”向“好不好、舒不舒适”加速跃迁。"
      ]
    },
    {
      id: "msn_seed_10",
      title: "博物馆“夜游”与沉浸式特展持续升温，传统文化消费焕发新活力",
      summary: "全国多家重点文博场馆延长周末开放时间并引入数字光影导览，文创集市与专家公益讲座一票难求，成为年轻人周末打卡新选择。",
      providerName: "光明日报",
      publishDate: "2026-11-26",
      readTimeMin: 4,
      category: "生活",
      posterSeed: 10,
      paragraphs: [
        "周五傍晚七点，刚刚结束一天工作的年轻白领走进市中心博物馆，在柔和灯光下细细端详青铜器铭文与宋代瓷器釉色。这种被称为“博物馆夜游”的文化休闲方式，正在全国各大城市迅速流行。",
        "为满足上班族与学生群体的观展需求，越来越多的场馆打破固定闭馆时间，在周末与节假日开设夜间专场，并搭配策展人导览、民乐快闪和文物修复微课堂等互动环节。",
        "借助增强现实（AR）导览眼镜与裸眼 3D 数字展陈，沉睡在玻璃柜中的古代画卷与建筑构件得以“活起来”，观众可以直观观察古人榫卯结构拼接与矿石颜料研磨过程。",
        "文化学者表示，博物馆正在从单一的文物收藏场所转变为融审美教育、城市社交与创意消费于一体的公共客厅。"
      ]
    },
    {
      id: "msn_seed_11",
      title: "冬季科学养生指南：室内保湿通风与规律微运动同样关键",
      summary: "气象转冷后昼夜温差加大，呼吸科与营养科医生提醒市民注意室内空气湿度调节，保持均衡膳食与适度有氧锻炼。",
      providerName: "人民日报健康客户端",
      publishDate: "2026-11-22",
      readTimeMin: 3,
      category: "生活",
      posterSeed: 11,
      paragraphs: [
        "随着冷空气频繁南下，北方开启集中供暖、南方湿冷感增强，许多人在秋冬季节容易出现咽喉干燥、皮肤紧绷与早起乏力等不适症状。",
        "健康专家建议，供暖房间应每天定时开窗通风两次，每次十五分钟左右，并将室内相对湿度控制在 45% 至 55% 之间。使用加湿器时建议注入凉白开或纯净水，并每周清洗水箱避免微生物滋生。",
        "在运动方面，冬季清晨气温较低，有心血管基础疾病的人群不宜过早进行剧烈户外晨练，可选择上午十点后阳光充足时快走，或在室内完成八段锦、拉伸操等温和练习。"
      ]
    },
    {
      id: "msn_seed_12",
      title: "精品手冲与“茶咖融合”走红街区小店，慢生活饮品折射消费新趋势",
      summary: "将乌龙茶、陈皮、桂花等东方风味融入现代咖啡萃取工艺，各地社区独立咖啡馆凭借个性化体验吸引大量回头客。",
      providerName: "界面新闻",
      publishDate: "2026-11-18",
      readTimeMin: 3,
      category: "生活",
      posterSeed: 12,
      paragraphs: [
        "走在各大城市的梧桐街区或老巷弄里，不难发现独立咖啡馆的菜单正悄然发生变化。除了传统的美式与拿铁，加入凤凰单丛茶汤、陈皮糖浆或鲜桂花酿的特调饮品频繁登上招牌榜单。",
        "这类“茶咖融合”饮品既保留了咖啡醇厚的烘焙香气，又融入了中式茶饮清爽回甘的层次感，降低了高浓度咖啡因带来的苦涩门槛，在年轻消费群体中口碑颇佳。",
        "与追求标准化快速出杯的连锁门店不同，社区小店往往更注重空间氛围与邻里交流。老板们定期举办烘焙分享会或读书沙龙，让一杯十几分钟的手冲饮品成为都市人短暂放空的治愈时刻。"
      ]
    }
  ];

  function _mapCategory(url, fallback) {
    const combined = (String(url || "") + " " + String(fallback || "")).toLowerCase();
    if (combined.indexOf("/tech/") !== -1 || combined.indexOf("technology") !== -1) {
      return "科技";
    }
    if (combined.indexOf("/money/") !== -1 || combined.indexOf("/finance/") !== -1) {
      return "财经";
    }
    if (
      combined.indexOf("/lifestyle/") !== -1 ||
      combined.indexOf("/health/") !== -1 ||
      combined.indexOf("/travel/") !== -1
    ) {
      return "生活";
    }
    return "要闻";
  }

  function _normalizeDate(rawDate) {
    const s = String(rawDate || "").trim();
    if (s.length >= 10 && /^\d{4}-\d{2}-\d{2}/.test(s)) {
      return s.slice(0, 10);
    }
    return "2026-11-26";
  }

  function _hashCode(str) {
    let h = 0;
    for (let i = 0; i < str.length; i++) {
      h = (h * 31 + str.charCodeAt(i)) | 0;
    }
    return h < 0 ? -h : h;
  }

  function _parseCard(card) {
    if (!card || typeof card !== "object") return null;
    const id = String(card.id || "").trim();
    const title = String(card.title || "").trim();
    if (!id || !title) return null;

    const abs = String(card.abstract || card.subtitle || "").trim();
    const summary = abs || title;

    let providerName = "MSN 资讯";
    if (card.provider && typeof card.provider === "object") {
      const pName = String(card.provider.name || "").trim();
      if (pName) providerName = pName;
    }

    const sourceUrl = String(card.url || "").trim();
    const category = _mapCategory(sourceUrl, card.category);

    let imageUrl = "";
    if (Array.isArray(card.images) && card.images.length > 0 && card.images[0]) {
      const candidate = String(card.images[0].url || "").trim();
      if (candidate.startsWith("http://") || candidate.startsWith("https://")) {
        imageUrl = candidate;
      }
    }

    const publishDate = _normalizeDate(card.publishedDateTime || card.createdDateTime);
    const parsedRead = Number(card.readTimeMin);
    const readTimeMin = Number.isFinite(parsedRead)
      ? Math.max(1, Math.min(30, Math.trunc(parsedRead)))
      : 3;

    return {
      id: id,
      title: title,
      summary: summary,
      providerName: providerName,
      publishDate: publishDate,
      readTimeMin: readTimeMin,
      category: category,
      imageUrl: imageUrl,
      sourceUrl: sourceUrl,
      paragraphs: [summary],
      posterSeed: _hashCode(id)
    };
  }

  function _parseFeedJson(rawJson) {
    let decoded;
    try {
      decoded = JSON.parse(rawJson);
    } catch (_) {
      return [];
    }
    if (!decoded || typeof decoded !== "object" || !Array.isArray(decoded.sections)) {
      return [];
    }

    const out = [];
    const seen = Object.create(null);

    function visitCard(node, depth) {
      if (!node || typeof node !== "object" || depth > 8 || out.length >= 100) {
        return;
      }
      const cardType = String(node.type || "").toLowerCase();
      if (cardType === "article") {
        const item = _parseCard(node);
        if (item && !seen[item.id]) {
          seen[item.id] = true;
          out.push(item);
        }
      }
      if (Array.isArray(node.subCards)) {
        for (let i = 0; i < node.subCards.length; i++) {
          visitCard(node.subCards[i], depth + 1);
        }
      }
    }

    for (let i = 0; i < decoded.sections.length; i++) {
      const section = decoded.sections[i];
      if (!section || !Array.isArray(section.cards)) continue;
      for (let j = 0; j < section.cards.length; j++) {
        visitCard(section.cards[j], 0);
      }
    }
    return out;
  }

  function _cleanText(raw) {
    return String(raw || "").replace(/\s+/g, " ").trim();
  }

  globalThis.plugin = {
    getCategories: function () {
      return CATEGORIES;
    },

    getArticles: async function (params) {
      const liveMode = !params || params.liveMode !== false;
      if (!liveMode) {
        return SEED_ARTICLES;
      }
      try {
        const res = await host.http.request({ url: FEED_URL, method: "GET" });
        if (!res || res.status < 200 || res.status >= 300 || !res.body) {
          return SEED_ARTICLES;
        }
        const parsed = _parseFeedJson(res.body);
        return parsed.length > 0 ? parsed : SEED_ARTICLES;
      } catch (_) {
        return SEED_ARTICLES;
      }
    },

    getArticleDetail: async function (params) {
      const articleId = params && params.id ? String(params.id).trim() : "";
      const liveMode = !params || params.liveMode !== false;
      for (let i = 0; i < SEED_ARTICLES.length; i++) {
        if (SEED_ARTICLES[i].id === articleId) {
          return SEED_ARTICLES[i];
        }
      }
      if (!liveMode || !articleId || articleId.startsWith("msn_seed_")) {
        return null;
      }
      try {
        const detailUrl =
          "https://assets.msn.com/content/view/v2/Detail/zh-cn/" +
          encodeURIComponent(articleId);
        const res = await host.http.request({ url: detailUrl, method: "GET" });
        if (!res || res.status < 200 || res.status >= 300 || !res.body) {
          return null;
        }
        const decoded = JSON.parse(res.body);
        const bodyHtml = decoded && decoded.body ? String(decoded.body) : "";
        if (!bodyHtml.trim()) {
          return null;
        }
        const safeHtml = bodyHtml
          .replace(/<script\b[^>]*>[\s\S]*?<\/script>/gi, " ")
          .replace(/<style\b[^>]*>[\s\S]*?<\/style>/gi, " ");
        const rawParagraphs = await host.html.select(safeHtml, "p");
        const paragraphs = [];
        for (let i = 0; i < rawParagraphs.length; i++) {
          const text = _cleanText(rawParagraphs[i]);
          if (text) paragraphs.push(text);
        }
        if (paragraphs.length === 0) {
          const fallback = await host.html.select(safeHtml, "body");
          for (let i = 0; i < fallback.length; i++) {
            const text = _cleanText(fallback[i]);
            if (text) paragraphs.push(text);
          }
        }
        const rawImages = await host.html.selectAttr(safeHtml, "img", "src");
        const imageUrls = [];
        for (let i = 0; i < rawImages.length; i++) {
          const u = String(rawImages[i] || "").trim();
          if (u.startsWith("http://") || u.startsWith("https://")) {
            imageUrls.push(u);
          }
        }
        return {
          id: articleId,
          paragraphs: paragraphs,
          imageUrls: imageUrls
        };
      } catch (_) {
        return null;
      }
    }
  };
})();
