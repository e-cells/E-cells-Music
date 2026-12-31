// player_controller.settings.dart —— PlayerController 的职责分片：设置/持久化/计时器（音质与开关设置/播放状态恢复/睡眠定时器/听歌时长统计）。成员声明与字段见 player_controller.dart。
part of 'player_controller.dart';

mixin _PlayerSettings on _PlayerControllerBase {
  Future<void> setAddListeningTimeEnabled(bool enabled) async {
    if (addListeningTimeEnabled == enabled) {
      return;
    }
    addListeningTimeEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_listenTimeSettingKey, enabled);
    if (!enabled) {
      _resetListeningTimeTracker();
    } else {
      _syncListeningTimeTracker();
    }
    notifyListeners();
  }

  Future<void> setKeepScreenOnEnabled(bool enabled) async {
    if (keepScreenOnEnabled == enabled) {
      return;
    }
    keepScreenOnEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keepScreenOnSettingKey, enabled);
    notifyListeners();
  }

  /// 开关歌词页切歌键（issue #3：默认关，保持 QQ 音乐原版底栏观感）。
  Future<void> setLyricPageSkipButtonsEnabled(bool enabled) async {
    if (lyricPageSkipButtonsEnabled == enabled) return;
    lyricPageSkipButtonsEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_lyricPageSkipButtonsSettingKey, enabled);
    notifyListeners();
  }

  Future<void> setAudioQuality(
    AudioQuality quality, {
    bool reloadCurrent = false,
  }) async {
    final sameQuality = audioQuality == quality;
    if (sameQuality && !reloadCurrent) {
      return;
    }

    audioQuality = quality;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_audioQualitySettingKey, quality.apiValue);
    notifyListeners();

    if (reloadCurrent && currentSong != null && !sameQuality) {
      await _reloadCurrentSongForQuality();
    }
  }

  /// 开关音质智能切换（播放失败时自动降级重试）。
  Future<void> setSmartQualityEnabled(bool enabled) async {
    if (smartQualityEnabled == enabled) return;
    smartQualityEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_smartQualitySettingKey, enabled);
    notifyListeners();
  }

  /// 开关移动数据下后台缓存。
  ///
  /// 关闭（默认）时蜂窝网络只预取歌词，不下载音频；
  /// 打开后蜂窝网络也允许下一首预缓存 + 播后缓存。
  Future<void> setAllowCellularPrecache(bool enabled) async {
    if (allowCellularPrecache == enabled) return;
    allowCellularPrecache = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_allowCellularPrecacheSettingKey, enabled);
    notifyListeners();
  }

  /// 开关开机自启播放歌曲功能。
  Future<void> setAutoPlayOnStartupEnabled(bool enabled) async {
    if (autoPlayOnStartupEnabled == enabled) return;
    autoPlayOnStartupEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_autoPlayOnStartupSettingKey, enabled);
    notifyListeners();
  }

  /// 开关「推荐过滤已收藏歌曲」（默认开启，减少每日推荐与红心歌单重叠）。
  Future<void> setFilterLikedInRecommendations(bool enabled) async {
    if (filterLikedInRecommendations == enabled) return;
    filterLikedInRecommendations = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_filterLikedInRecommendationsSettingKey, enabled);
    notifyListeners();
  }

  /// 开机自启播放内容（'resume' = 继续播放 / 'daily' = 每日推荐）。
  /// 非法持久化值回落默认 'resume'。
  Future<void> setStartupPlaySource(String source) async {
    final next = source == 'daily' ? 'daily' : 'resume';
    if (startupPlaySource == next) return;
    startupPlaySource = next;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_startupPlaySourceSettingKey, next);
    notifyListeners();
  }

  /// 语音搜歌模式（易格同款）：'all' = 全部结果入队 / 'first' = 仅播首曲。
  /// 非法持久化值回落默认 'all'。
  Future<void> setVoiceSearchMode(String mode) async {
    final next = mode == 'first' ? 'first' : 'all';
    if (voiceSearchMode == next) return;
    voiceSearchMode = next;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_voiceSearchModeSettingKey, next);
    notifyListeners();
  }

  /// 开关连接新音频设备自动播放功能。
  Future<void> setAutoPlayOnDeviceConnected(bool enabled) async {
    if (autoPlayOnDeviceConnected == enabled) return;
    autoPlayOnDeviceConnected = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_autoPlayOnDeviceConnectedSettingKey, enabled);
    notifyListeners();
  }

  /// 读取本地播放统计。
  Future<PlaybackStats> getPlaybackStats() => _statsService.getStats();

  /// 清空本地播放统计。
  Future<void> clearPlaybackStats() => _statsService.clear();

  /// 读取播放历史。
  Future<List<Song>> getPlaybackHistory({int limit = 100}) =>
      _historyService.getHistory(limit: limit);

  /// 读取播放历史总数（轻量计数，不反序列化 Song 对象）。
  Future<int> getPlaybackHistoryCount() => _historyService.count();

  /// 清空播放历史。
  Future<void> clearPlaybackHistory() => _historyService.clear();

  /// 切音质后重载当前歌曲（不断队列、不断歌词，尽量原位继续）。
  ///
  /// 与 playSong 共用同一套守卫：换源深度计数（防 completed 插队）、
  /// 解析/加载期 hash 校验（旧音质不抢新歌引擎）、智能音质降级与
  /// VIP 领取重试（经 [_resolvePlayUrl]），定位走公开 [seek]。
  Future<void> _reloadCurrentSongForQuality() async {
    final song = currentSong;
    if (song == null) {
      return;
    }

    final resumePlayback = isPlaying;
    final targetPosition = smoothPosition;
    isPreparing = true;
    errorMessage = null;
    _tailSkipExhausted = false;
    _changingSourceDepth++;
    // 切旧分析，避免旧歌 LUFS 回调算进新音质增益
    unawaited(_loudness.cancelAnalysis());
    notifyListeners();

    try {
      String url;
      String? networkUrl;
      final local = downloadController?.localPathFor(song, audioQuality);
      if (local != null) {
        url = local;
      } else if (song.source == SongSource.local) {
        url = song.id;
      } else {
        // 复用主路径解析：云盘/网易/智能降级语义与 playSong 一致
        final playUrl = await _resolvePlayUrl(song);
        // 解析耗时数秒，期间用户可能已切歌：旧音质不得抢引擎
        if (currentSong?.hash != song.hash) {
          debugPrint('[易格][player] 切音质解析期间已切歌，丢弃旧结果');
          return;
        }
        if (playUrl.url.isEmpty) {
          throw Exception('当前音质暂时没有可播放地址');
        }
        url = playUrl.url;
        networkUrl = playUrl.url;
      }
      // 响度均衡:切换音质/重载后 URL 可能变化。先查缓存命中即 instant 应用,
      // 未命中则播放中分析后渐变(序号守卫会丢弃旧结果)。
      _currentLoudnessUrl = url;
      final pre = _loudness.gainFromCache(song.hash);
      if (pre.fromCache) {
        _pendingGainDb = pre.gainDb;
        unawaited(_applyLoudnessGain(instant: true));
      } else {
        // 未命中(清过缓存等罕见场景):与 playSong 同语义,先中性化旧增益,
        // 真实增益分析出来前按原始响度播放。
        _resetStaleLoudnessGain();
      }
      unawaited(_analyzeAndApplyLoudness(song: song, url: url));
      await _audioHandler.loadSong(
        song: song,
        url: url,
        queueSongs: queue,
        queueIndex: currentIndex,
      );
      // 加载期间同样可能被切歌抢先：旧音质的 seek/play 全部作废
      if (currentSong?.hash != song.hash) {
        debugPrint('[易格][player] 切音质加载期间已切歌，中止旧后续动作');
        return;
      }
      if (targetPosition > Duration.zero) {
        // 走公开 seek：serial/clamp/notify 语义与手势一致
        await seek(targetPosition);
      }
      if (currentSong?.hash != song.hash) return;
      if (resumePlayback) {
        // 有界等待平台确认：Android 端无界 await 会拖到曲末，把换源深度与
        // isPreparing 钉死（详见 _kPlayConfirmTimeout）。
        await _requestPlayback();
      }
      // 切音质后后台缓存（同样受蜂窝门控约束）
      if (networkUrl != null && isAudioPrecacheAllowed) {
        unawaited(
          downloadController?.cacheForPlayback(song, audioQuality, networkUrl),
        );
      }
    } catch (error) {
      if (_disposed) return;
      // VIP 过期：领取后走完整播放流程重试（保留定位）
      if (error is VipRequiredException && vipClaim != null) {
        final claimed = await _tryClaimVipAndRetry(
          song,
          queue: queue,
          initialPosition: targetPosition > Duration.zero
              ? targetPosition
              : null,
          preserveClimax: true,
        );
        if (claimed) return;
      }
      if (currentSong?.hash != song.hash) {
        debugPrint('[易格][player] 切音质失败时歌曲已切换，跳过错误态');
        return;
      }
      errorMessage = error.toString();
    } finally {
      var depth = _changingSourceDepth;
      if (depth > 0) {
        depth = --_changingSourceDepth;
      }
      if (!_disposed) {
        // 与 playSong 的 finally 同一守卫归属规则：本流程被更新的切歌/切音质
        // 抢先时，不得清掉新流程的 isPreparing（加载态会提前消失）。
        if (depth == 0 && isPreparing) {
          isPreparing = false;
          notifyListeners();
        }
      }
    }
  }

  bool get isSleepTimerActive =>
      sleepTimerRemaining != null && sleepTimerRemaining! > Duration.zero;

  bool get isSleepFinishCurrentSong => _sleepFinishCurrentSong;
  bool get sleepFinishCurrentSongOption => _sleepFinishCurrentSongOption;

  /// Set a sleep timer that pauses playback immediately or after current song finishes when it expires.
  void setSleepTimer(Duration duration, {bool finishCurrentSong = false}) {
    _sleepFinishCurrentSongOption = finishCurrentSong;
    _sleepFinishCurrentSong = false;
    _sleepTimer?.cancel();
    _sleepTimerEnd = DateTime.now().add(duration);
    sleepTimerRemaining = duration;
    notifyListeners();

    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final end = _sleepTimerEnd;
      if (end == null) return;
      final remaining = end.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        if (_sleepFinishCurrentSongOption) {
          _sleepTimer?.cancel();
          _sleepTimer = null;
          _sleepTimerEnd = null;
          // 到期时若并未在播放，不存在"当前歌曲播完"，直接执行休眠清空状态；
          // 否则标记会残留，导致之后某个会话突然暂停。
          if (!isPlaying) {
            _executeSleepTimer();
          } else {
            _sleepFinishCurrentSong = true;
            notifyListeners();
          }
        } else {
          _executeSleepTimer();
        }
      } else {
        sleepTimerRemaining = remaining;
        notifyListeners();
      }
    });
  }

  /// Set a sleep timer that finishes the current song, then stops.
  void setSleepTimerFinishSong(Duration duration) {
    setSleepTimer(duration, finishCurrentSong: true);
  }

  /// 更新「播完当前歌曲再停止」偏好。
  ///
  /// 无定时器运行时也要记住该偏好——用户常先打开开关再选时长；
  /// 旧实现仅在定时器已激活时写入，导致菜单里点了仍显示「关」。
  void updateSleepTimerOption(bool finishCurrentSong) {
    _sleepFinishCurrentSongOption = finishCurrentSong;
    // 定时已到期且在等播完时，关掉开关应立即休眠。
    if (!finishCurrentSong && _sleepFinishCurrentSong) {
      _executeSleepTimer();
      return;
    }
    notifyListeners();
  }

  void cancelSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTimerEnd = null;
    _sleepFinishCurrentSong = false;
    _sleepFinishCurrentSongOption = false;
    sleepTimerRemaining = null;
    notifyListeners();
  }

  void _executeSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTimerEnd = null;
    _sleepFinishCurrentSong = false;
    _sleepFinishCurrentSongOption = false;
    sleepTimerRemaining = null;
    notifyListeners();
    unawaited(_audioHandler.pause());
  }

  @override
  void _scheduleSavePlaybackState() {
    _saveStateTimer?.cancel();
    _saveStateTimer = Timer(const Duration(milliseconds: 500), () {
      unawaited(_savePlaybackState());
    });
  }

  /// 立即落盘播放状态（取消防抖）。
  ///
  /// 供桌面退出路径（DesktopWindow.quitGracefully 注册的退出前钩子）
  /// 调用：硬终止进程不做任何异步收尾，防抖窗口内的切歌必须先刷写，
  /// 否则下次启动恢复到上一首歌。
  Future<void> flushPlaybackState() async {
    _saveStateTimer?.cancel();
    _saveStateTimer = null;
    await _savePlaybackState();
  }

  Future<void> _savePlaybackState() async {
    final prefs = await SharedPreferences.getInstance();
    final state = {
      'queue': queue
          .take(_playbackStateMaxQueueSize)
          .map((s) => s.toCache())
          .toList(),
      'currentIndex': currentIndex,
      'playbackMode': playbackMode.name,
    };
    await prefs.setString(_playbackStateKey, jsonEncode(state));
  }

  Future<void> _restoreSettings() async {
    final prefs = await SharedPreferences.getInstance();
    addListeningTimeEnabled =
        prefs.getBool(_listenTimeSettingKey) ?? addListeningTimeEnabled;
    keepScreenOnEnabled =
        prefs.getBool(_keepScreenOnSettingKey) ?? keepScreenOnEnabled;
    lyricPageSkipButtonsEnabled =
        prefs.getBool(_lyricPageSkipButtonsSettingKey) ??
        lyricPageSkipButtonsEnabled;
    audioQuality = AudioQuality.fromApiValue(
      prefs.getString(_audioQualitySettingKey),
    );
    smartQualityEnabled =
        prefs.getBool(_smartQualitySettingKey) ?? smartQualityEnabled;
    allowCellularPrecache =
        prefs.getBool(_allowCellularPrecacheSettingKey) ??
        allowCellularPrecache;
    autoPlayOnStartupEnabled =
        prefs.getBool(_autoPlayOnStartupSettingKey) ?? autoPlayOnStartupEnabled;
    filterLikedInRecommendations =
        prefs.getBool(_filterLikedInRecommendationsSettingKey) ??
        filterLikedInRecommendations;
    // 开机自启播放内容恢复（非法值回落默认 resume）。
    startupPlaySource =
        prefs.getString(_startupPlaySourceSettingKey) == 'daily'
            ? 'daily'
            : 'resume';
    equalizerEnabled =
        prefs.getBool(_equalizerEnabledSettingKey) ?? equalizerEnabled;
    equalizerPresetName =
        prefs.getString(_equalizerPresetSettingKey) ?? equalizerPresetName;
    equalizerLevels = PlayerEqualizerLogic.restoreLevels(
      prefs.getString(_equalizerLevelsSettingKey),
      _defaultEqualizerLevels,
    );
    equalizerConfig = EqualizerConfig.fallback(equalizerLevels);
    bassBoostEnabled =
        prefs.getBool(_bassBoostEnabledSettingKey) ?? bassBoostEnabled;
    bassBoostStrength =
        prefs.getDouble(_bassBoostStrengthSettingKey) ?? bassBoostStrength;
    surroundEnabled =
        prefs.getBool(_surroundEnabledSettingKey) ?? surroundEnabled;
    surroundStrength =
        prefs.getDouble(_surroundStrengthSettingKey) ?? surroundStrength;
    audioInterruptionEnabled =
        prefs.getBool(_audioInterruptionEnabledSettingKey) ??
        audioInterruptionEnabled;
    autoResumeAfterInterruption =
        prefs.getBool(_autoResumeAfterInterruptionSettingKey) ??
        autoResumeAfterInterruption;
    autoPlayOnDeviceConnected =
        prefs.getBool(_autoPlayOnDeviceConnectedSettingKey) ??
        autoPlayOnDeviceConnected;
    bluetoothLyricsEnabled =
        prefs.getBool(_bluetoothLyricsEnabledSettingKey) ??
        bluetoothLyricsEnabled;
    // 逐曲歌词进度偏移：先恢复整张映射，当前歌的装载放到方法末尾
    // （此刻桌面歌词等设置已就绪，补推不会拿着半成品设置）。
    _restoreLyricOffsets(prefs);
    playbackSpeed = prefs.getDouble(_playbackSpeedSettingKey) ?? playbackSpeed;
    userVolume = (prefs.getDouble(_userVolumeSettingKey) ?? userVolume).clamp(
      0.0,
      1.0,
    );
    desktopLyricsEnabled =
        prefs.getBool(_desktopLyricsEnabledSettingKey) ?? desktopLyricsEnabled;
    lockScreenLyricsEnabled =
        prefs.getBool(_lockScreenLyricsEnabledSettingKey) ??
        lockScreenLyricsEnabled;
    final dlVersion = prefs.getInt(_desktopLyricsSettingsVersionKey) ?? 0;
    if (dlVersion >= _desktopLyricsSettingsVersion) {
      final dlSettingsRaw = prefs.getString(_desktopLyricsSettingsKey);
      if (dlSettingsRaw != null && dlSettingsRaw.isNotEmpty) {
        try {
          final map = jsonDecode(dlSettingsRaw);
          if (map is Map<String, dynamic>) {
            desktopLyricsSettings = DesktopLyricsSettings.fromMap(map);
            // 一次性把存量 'center' 迁到新的默认 'split'（左右分离）。
            // 行为等价：单行下 split 渲染与 center 完全一致；双行历史上
            // 忽略 alignment，'center' 不可能是用户对双行的选择。
            final alignmentMigrated =
                prefs.getBool(_desktopLyricsAlignmentMigratedKey) ?? false;
            if (!alignmentMigrated) {
              if (desktopLyricsSettings.alignment ==
                  DesktopLyricsAlignment.center) {
                desktopLyricsSettings = desktopLyricsSettings.copyWith(
                  alignment: DesktopLyricsAlignment.split,
                );
                await prefs.setString(
                  _desktopLyricsSettingsKey,
                  jsonEncode(desktopLyricsSettings.toMap()),
                );
              }
              await prefs.setBool(_desktopLyricsAlignmentMigratedKey, true);
            }
          }
        } catch (_) {}
      } else {
        // v2 已是最新但尚无持久化（新安装）：按平台取默认值，
        // 桌面透明单行，移动端双行 + 50% 背景。
        desktopLyricsSettings = DesktopLyricsSettings.platformDefault(
          isDesktop: isDesktopFormFactor,
        );
      }
    } else {
      // 旧版本残留直接丢弃，并把版本号写到最新，避免每次启动重复判断。
      // 必须同时删除旧 JSON：只写版本号的话，下次启动 dlVersion 已达标，
      // 上面的读取分支会把 v1 的旧值（旧透明度/字号/锁定态）重新 parse
      // 回来——首启是新默认值、二启复活旧样式，来回翻转。
      // 新安装的默认值按平台取（桌面透明双行 / 移动半透双行），
      // 存量老用户不强制迁移（已有持久化在上个分支原样保留）。
      desktopLyricsSettings = DesktopLyricsSettings.platformDefault(
        isDesktop: isDesktopFormFactor,
      );
      await prefs.remove(_desktopLyricsSettingsKey);
      await prefs.setInt(
        _desktopLyricsSettingsVersionKey,
        _desktopLyricsSettingsVersion,
      );
    }
    // Android 桌面歌词（易格方案）设置恢复：版本不符走一次性迁移——
    // 老用户旧 desktop_lyrics_settings 里能对应上的（字号/单双行/锁定）
    // 平移过来，其余（色板/主题/描边/对齐/宽度/偏移）用易格默认值。
    final alVersion = prefs.getInt(_androidLyricSettingsVersionKey) ?? 0;
    if (alVersion >= _androidLyricSettingsVersion) {
      final alSettingsRaw = prefs.getString(_androidLyricSettingsKey);
      if (alSettingsRaw != null && alSettingsRaw.isNotEmpty) {
        try {
          final map = jsonDecode(alSettingsRaw);
          if (map is Map<String, dynamic>) {
            androidLyricSettings = AndroidLyricSettings.fromMap(map);
          }
        } catch (_) {}
      }
    } else {
      final legacyDefaults = const DesktopLyricsSettings();
      final legacyRaw = prefs.getString(_desktopLyricsSettingsKey);
      var legacy = legacyDefaults;
      if (legacyRaw != null && legacyRaw.isNotEmpty) {
        try {
          final map = jsonDecode(legacyRaw);
          if (map is Map<String, dynamic>) {
            legacy = DesktopLyricsSettings.fromMap(map);
          }
        } catch (_) {}
      }
      androidLyricSettings = AndroidLyricSettings(
        fontSize: legacy.fontSize.clamp(
          AndroidLyricSettings.fontSizeMin,
          AndroidLyricSettings.fontSizeMax,
        ),
        doubleLine: !legacy.singleLine,
        locked: legacy.locked,
      );
      await prefs.setString(
        _androidLyricSettingsKey,
        jsonEncode(androidLyricSettings.toMap()),
      );
      await prefs.setInt(
        _androidLyricSettingsVersionKey,
        _androidLyricSettingsVersion,
      );
    }
    // Android 锁屏歌词外观配置恢复。
    final lsVersion = prefs.getInt(_lockScreenLyricSettingsVersionKey) ?? 0;
    if (lsVersion >= _lockScreenLyricSettingsVersion) {
      final lsRaw = prefs.getString(_lockScreenLyricSettingsKey);
      if (lsRaw != null && lsRaw.isNotEmpty) {
        try {
          final map = jsonDecode(lsRaw);
          if (map is Map<String, dynamic>) {
            lockScreenLyricSettings = LockScreenLyricSettings.fromMap(map);
          }
        } catch (_) {}
      }
    } else {
      lockScreenLyricSettings = const LockScreenLyricSettings();
      await prefs.setString(
        _lockScreenLyricSettingsKey,
        jsonEncode(lockScreenLyricSettings.toMap()),
      );
      await prefs.setInt(
        _lockScreenLyricSettingsVersionKey,
        _lockScreenLyricSettingsVersion,
      );
    }
    // 语音搜歌模式恢复（非法值回落默认 all）。
    voiceSearchMode =
        prefs.getString(_voiceSearchModeSettingKey) == 'first' ? 'first' : 'all';
    // 本方法从构造函数 unawaited 发起，任何 await 之后都可能已被 dispose
    // （测试里创建后即刻销毁是常态）：继续通知/驱动引擎都会踩
    // "used after being disposed"。
    if (_disposed) return;
    unawaited(audioPlayer.setSpeed(playbackSpeed));
    // 恢复用户音量到引擎（响度关闭时即最终值；开启后首播的 instant
    // 应用会再按系数合成一次，此处只保证恢复后、首播前的一致性）
    unawaited(audioPlayer.setVolume(userVolume));
    // 无论当前是否开启都同步设置到桥接：桥接的 settings 缓存是创建
    // 悬浮窗时随 createWindow 参数下发的内容源，若仅在已开启时同步，
    // 「上次锁定 → 本次启动后才开启」会以默认设置（未锁定）建窗，
    // 丢失用户的锁定/字号偏好。Android（易格方案）同理补推一次：原生
    // onCreate 也会从自己的 prefs 恢复，这里是首帧保险。
    if (isDesktopFormFactor) {
      unawaited(_desktopLyrics.updateSettings(desktopLyricsSettings));
    } else {
      unawaited(_androidLyric.updateSettings(androidLyricSettings));
      // Android（易格方案）：常显 + 开关跨启动持久化——恢复为开启时启动
      // 即重建悬浮窗（易格同行为），不等到第一首 playSong。
      if (desktopLyricsEnabled) {
        unawaited(_syncDesktopLyricsVisibility());
      }
      unawaited(_lockScreenLyric.updateSettings(lockScreenLyricSettings));
      if (lockScreenLyricsEnabled) {
        unawaited(_syncLockScreenLyricsAll());
      }
    }
    _syncListeningTimeTracker();
    unawaited(_refreshEqualizerConfig());
    unawaited(_applyEqualizer());
    unawaited(_applyBassBoost());
    unawaited(_applySurround());
    // 映射恢复完再对齐当前歌：构造函数里 _restorePlaybackState 也是
    // unawaited 发起，可能已经先把 currentSong 落定（那时映射还是空的）。
    // 只在映射里确有此歌时才装载：当前歌没有记录意味着原始进度，直接调用
    // 会把启动瞬间用户刚调好的偏移抹回 0（那次调整一定已经写进映射）。
    final offsetSong = currentSong;
    if (offsetSong != null && _lyricOffsets.containsKey(offsetSong.hash)) {
      _loadLyricOffsetForSong(offsetSong);
    }
    notifyListeners();
  }

  Future<void> _restorePlaybackState() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_playbackStateKey);
    if (raw == null || raw.isEmpty) return;

    try {
      final state = jsonDecode(raw) as Map<String, dynamic>;
      final queueList = (state['queue'] as List? ?? [])
          .whereType<Map<String, dynamic>>()
          .map(Song.fromCache)
          .toList();
      if (queueList.isEmpty) return;

      // 与启动播放路径的竞态防护：prefs 慢速加载（冷启动磁盘繁忙）时，
      // 开机自启「每日推荐」可能在恢复完成前就已起播（currentSong 非空）。
      // 此时不得用上次队列整队覆盖在播会话——轻则曲末切回旧队列、洗牌
      // 状态错乱，重则在途的起播/曲末切歌被 playSong 的「已切歌」守卫
      // 放弃，队列停在曲尾不再前进（实测：随机播放播完一首即停）。
      // 只恢复播放模式偏好，洗牌队列按在播队列原位重建。
      if (currentSong != null) {
        if (_disposed) return;
        final modeName = state['playbackMode'] as String?;
        if (modeName != null) {
          playbackMode = PlaybackMode.values.firstWhere(
            (m) => m.name == modeName,
            orElse: () => PlaybackMode.playlistLoop,
          );
        }
        if (playbackMode == PlaybackMode.shuffle) {
          _shuffleQueue.reset(queue.length, currentIndex: currentIndex);
        }
        hasRestoredPlaybackState = true;
        // 在播会话 + 恢复后的模式偏好一并落盘，防止下次启动读到
        // 起播时（设置未恢复）写入的默认模式把偏好冲掉。
        _scheduleSavePlaybackState();
        notifyListeners();
        return;
      }

      queue = queueList;
      final index = (state['currentIndex'] as int? ?? 0).clamp(
        0,
        queueList.length - 1,
      );
      currentSong = queueList[index];

      final modeName = state['playbackMode'] as String?;
      if (modeName != null) {
        playbackMode = PlaybackMode.values.firstWhere(
          (m) => m.name == modeName,
          orElse: () => PlaybackMode.playlistLoop,
        );
      }

      if (playbackMode == PlaybackMode.shuffle) {
        _shuffleQueue.reset(queue.length, currentIndex: index);
      }

      // 恢复元数据占位 + 补拉：此前只还原了队列/当前歌曲，引擎时长、
      // 歌词、高潮全是空的——未开启自动播放时进播放页就是 00:00 +
      // 暂无歌词 + 无高潮标记。时长先用歌曲元数据占位（引擎加载后覆盖），
      // 歌词走缓存优先（30 天）+ 静默刷新，高潮走网络补拉。
      duration = currentSong?.duration ?? Duration.zero;

      // 与 _restoreSettings 同理：构造函数 unawaited 发起，await 之后
      // 可能已 dispose，不得再通知或触发补拉。
      if (_disposed) return;
      hasRestoredPlaybackState = true;
      notifyListeners();
      final restored = currentSong;
      if (restored != null) {
        // 恢复出来的这首歌可能带过歌词进度偏移（映射此刻通常已就绪；
        // 万一晚到，_restoreSettings 末尾还会再对齐一次）。
        _loadLyricOffsetForSong(restored);
        unawaited(loadLyrics(restored));
        unawaited(_loadClimax(restored));
      }
    } catch (error) {
      // 恢复失败不阻断启动，但持久化数据半损坏（字段类型变化等）时必须
      // 留有线索，否则"重启后队列静默丢失"无从排查。
      debugPrint('[易格][player] 播放状态恢复失败（跳过）: $error');
    }
  }

  void _syncListeningTimeTracker() {
    final shouldTrack =
        addListeningTimeEnabled && isPlaying && currentSong != null;
    if (shouldTrack) {
      _listenTimeStartedAt ??= DateTime.now();
      _listenTimeTimer ??= Timer.periodic(
        _listenTimeCheckInterval,
        (_) => unawaited(_maybeReportListeningTime()),
      );
      return;
    }

    _pauseListeningTimeTracker();
  }

  void _pauseListeningTimeTracker() {
    final startedAt = _listenTimeStartedAt;
    if (startedAt != null) {
      _pendingListenTime += DateTime.now().difference(startedAt);
      _listenTimeStartedAt = null;
    }
    _listenTimeTimer?.cancel();
    _listenTimeTimer = null;
  }

  void _resetListeningTimeTracker() {
    _listenTimeStartedAt = null;
    _pendingListenTime = Duration.zero;
    _listenTimeTimer?.cancel();
    _listenTimeTimer = null;
  }

  Duration _trackedListeningTime() {
    final startedAt = _listenTimeStartedAt;
    if (startedAt == null) {
      return _pendingListenTime;
    }
    return _pendingListenTime + DateTime.now().difference(startedAt);
  }

  /// 单曲实际播放超过 [_playHistoryReportThreshold]（20 秒）后静默上报给酷狗，
  /// 用于刷新官方推荐画像；本地/WebDAV 歌曲与无有效 ID 歌曲自动跳过。
  void _maybeReportPlayHistory(Duration pos) {
    if (!isPlaying || isPreparing) return;
    if (pos < _playHistoryReportThreshold) return;
    final song = currentSong;
    if (song == null || song.hash.isEmpty) return;
    if (song.source != SongSource.kugou) return;
    if (_reportedPlayHistoryHash == song.hash) return;
    final mixSongId = (song.albumAudioId ?? song.id).trim();
    if (mixSongId.isEmpty || int.tryParse(mixSongId) == null) return;
    _reportedPlayHistoryHash = song.hash;
    unawaited(
      _api
          .reportPlayHistory(mixSongId: mixSongId)
          .catchError((Object _) {}),
    );
  }

  Future<void> _maybeReportListeningTime() async {
    if (_isReportingListenTime || !addListeningTimeEnabled) {
      return;
    }
    if (_trackedListeningTime() < _listenTimeReportInterval) {
      return;
    }

    _isReportingListenTime = true;
    try {
      await _api.addListeningTime();
      // 上报成功，同步记录本地统计的听歌时长
      unawaited(_statsService.addListenTime(_listenTimeReportInterval));
      final stillPlaying = isPlaying && currentSong != null;
      final remainder = _trackedListeningTime() - _listenTimeReportInterval;
      _pendingListenTime = remainder > Duration.zero
          ? remainder
          : Duration.zero;
      _listenTimeStartedAt = stillPlaying ? DateTime.now() : null;
      if (!stillPlaying) {
        _listenTimeTimer?.cancel();
        _listenTimeTimer = null;
      }
    } catch (error) {
      debugPrint('[易格][listen-time] report failed: $error');
    } finally {
      _isReportingListenTime = false;
    }
  }
}
