import 'package:flutter/material.dart';

import '../../controllers/webdav_controller.dart';
import '../widgets/toast.dart';

/// WebDAV 服务器设置与主目录选择页面。
class WebDavSettingsPage extends StatefulWidget {
  const WebDavSettingsPage({
    super.key,
    required this.controller,
  });

  final WebDavController controller;

  @override
  State<WebDavSettingsPage> createState() => _WebDavSettingsPageState();
}

class _WebDavSettingsPageState extends State<WebDavSettingsPage> {
  late final TextEditingController _urlController;
  late final TextEditingController _usernameController;
  late final TextEditingController _passwordController;
  late final TextEditingController _rootPathController;
  late bool _allowSelfSignedCert;

  bool _obscurePassword = true;
  bool _isTesting = false;
  bool _isSaving = false;
  String? _testResult;
  bool _testSuccess = false;

  @override
  void initState() {
    super.initState();
    final config = widget.controller.config;
    _urlController = TextEditingController(text: config.serverUrl);
    _usernameController = TextEditingController(text: config.username);
    _passwordController = TextEditingController(text: config.password);
    _rootPathController = TextEditingController(text: config.rootPath);
    _allowSelfSignedCert = config.allowSelfSignedCert;
  }

  @override
  void dispose() {
    _urlController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _rootPathController.dispose();
    super.dispose();
  }

  WebDavConfig _buildCurrentConfig() {
    return WebDavConfig(
      serverUrl: _urlController.text.trim(),
      username: _usernameController.text.trim(),
      password: _passwordController.text.trim(),
      rootPath: _rootPathController.text.trim().isEmpty
          ? '/'
          : _rootPathController.text.trim(),
      allowSelfSignedCert: _allowSelfSignedCert,
    );
  }

  Future<void> _testConnection() async {
    final config = _buildCurrentConfig();
    if (!config.isConfigured) {
      Toast.show('请先填写 WebDAV 服务器地址');
      return;
    }

    setState(() {
      _isTesting = true;
      _testResult = null;
    });

    final result = await widget.controller.testConnection(config);
    if (!mounted) return;

    setState(() {
      _isTesting = false;
      _testSuccess = result.success;
      _testResult = result.success ? '连接成功！服务器可用' : '连接失败: ${result.error}';
    });

    if (result.success) {
      Toast.show('WebDAV 连接成功');
    }
  }

  Future<void> _browseDirectories() async {
    final config = _buildCurrentConfig();
    if (!config.isConfigured) {
      Toast.show('请先填写服务器地址并确保连接正常');
      return;
    }

    // 打开全屏/对话框浏览目录树
    final selected = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _DirectoryPickerSheet(
        controller: widget.controller,
        config: config,
        initialPath: _rootPathController.text.trim().isEmpty
            ? '/'
            : _rootPathController.text.trim(),
      ),
    );

    if (selected != null && mounted) {
      setState(() {
        _rootPathController.text = selected;
      });
    }
  }

  Future<void> _saveAndSync() async {
    final config = _buildCurrentConfig();
    if (!config.isConfigured) {
      Toast.show('请填写 WebDAV 服务器地址');
      return;
    }

    setState(() => _isSaving = true);
    await widget.controller.updateConfig(config);
    if (!mounted) return;

    Toast.show('配置已保存，正在扫描主目录...');
    await widget.controller.sync();
    if (!mounted) return;
    setState(() => _isSaving = false);

    if (widget.controller.syncError != null) {
      Toast.show('扫描失败: ${widget.controller.syncError}');
    } else {
      Toast.show(
        '同步完成，已添加 ${widget.controller.playlists.length} 个分类歌单',
      );
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('WebDAV 服务器设置'),
        centerTitle: true,
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        children: [
          // 提示卡片
          Card(
            elevation: 0,
            color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(
                color: colorScheme.outlineVariant.withValues(alpha: 0.4),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Icon(Icons.info_outline_rounded, color: colorScheme.primary),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '在 WebDAV 中建立多个子文件夹（如华语流行、古典轻音乐），选择主目录后将自动添加所有子文件夹为歌单，并在酷狗音乐下架时作为替补音源。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),

          // 服务器地址
          TextField(
            controller: _urlController,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: '服务器地址 (URL) *',
              hintText: '如 https://dav.jianguoyun.com/dav/ 或 http://192.168.1.5:5005',
              prefixIcon: const Icon(Icons.cloud_outlined),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
          const SizedBox(height: 16),

          // 用户名
          TextField(
            controller: _usernameController,
            decoration: InputDecoration(
              labelText: '用户名 / 账号',
              hintText: 'WebDAV 用户名',
              prefixIcon: const Icon(Icons.person_outline),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
          const SizedBox(height: 16),

          // 密码
          TextField(
            controller: _passwordController,
            obscureText: _obscurePassword,
            decoration: InputDecoration(
              labelText: '密码 / 应用授权码',
              hintText: 'WebDAV 密码或独立密码',
              prefixIcon: const Icon(Icons.lock_outline),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscurePassword ? Icons.visibility_off : Icons.visibility,
                ),
                onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
              ),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
          const SizedBox(height: 8),

          // 允许自签名证书开关
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            value: _allowSelfSignedCert,
            title: const Text('信任自签名证书（局域网 / 私有 SSL）'),
            subtitle: Text(
              '群晖、TrueNAS 等私有 NAS 使用局域网 IP 或私有 CA 时请开启',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            onChanged: (val) => setState(() => _allowSelfSignedCert = val),
          ),
          const SizedBox(height: 12),

          // 主音乐目录
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  controller: _rootPathController,
                  decoration: InputDecoration(
                    labelText: '主音乐目录 (Root Path)',
                    hintText: '如 / 或 /Music 或 /我的音乐',
                    prefixIcon: const Icon(Icons.folder_open_rounded),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              FilledButton.tonal(
                onPressed: _isTesting ? null : _browseDirectories,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.explore_outlined, size: 18),
                    SizedBox(width: 6),
                    Text('浏览目录'),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // 测试结果提示
          if (_testResult != null) ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: _testSuccess
                    ? colorScheme.primaryContainer.withValues(alpha: 0.5)
                    : colorScheme.errorContainer.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Icon(
                    _testSuccess ? Icons.check_circle_rounded : Icons.error_rounded,
                    color: _testSuccess ? colorScheme.primary : colorScheme.error,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _testResult!,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: _testSuccess
                            ? colorScheme.onPrimaryContainer
                            : colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
          ],

          // 测试连接按钮
          OutlinedButton.icon(
            onPressed: _isTesting ? null : _testConnection,
            icon: _isTesting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.network_check_rounded),
            label: Text(_isTesting ? '正在测试连接...' : '测试服务器连接'),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
          const SizedBox(height: 16),

          // 保存并同步按钮
          FilledButton.icon(
            onPressed: _isSaving ? null : _saveAndSync,
            icon: _isSaving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.save_rounded),
            label: Text(_isSaving ? '正在同步歌单...' : '保存配置并自动扫描'),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 15),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ],
      ),
    );
  }
}

/// WebDAV 目录浏览与挑选 BottomSheet。
class _DirectoryPickerSheet extends StatefulWidget {
  const _DirectoryPickerSheet({
    required this.controller,
    required this.config,
    required this.initialPath,
  });

  final WebDavController controller;
  final WebDavConfig config;
  final String initialPath;

  @override
  State<_DirectoryPickerSheet> createState() => _DirectoryPickerSheetState();
}

class _DirectoryPickerSheetState extends State<_DirectoryPickerSheet> {
  late String _currentPath;
  List<WebDavItem> _directories = [];
  bool _isLoading = true;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _currentPath = widget.initialPath.isEmpty ? '/' : widget.initialPath;
    _loadDirectories(_currentPath);
  }

  Future<void> _loadDirectories(String path) async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final dirs = await widget.controller.listDirectories(path, widget.config);
      if (!mounted) return;
      setState(() {
        _currentPath = path;
        _directories = dirs;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.toString();
        _isLoading = false;
      });
    }
  }

  void _navigateUp() {
    if (_currentPath == '/') return;
    final parts = _currentPath.split('/').where((s) => s.isNotEmpty).toList();
    if (parts.length <= 1) {
      _loadDirectories('/');
    } else {
      parts.removeLast();
      _loadDirectories('/${parts.join('/')}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Container(
      height: MediaQuery.of(context).size.height * 0.75,
      decoration: BoxDecoration(
        color: theme.scaffoldBackgroundColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        children: [
          // 顶部把手与标题
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Column(
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: colorScheme.outlineVariant,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '选择主音乐目录',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
                // 当前路径导航栏
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.folder_special_rounded, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _currentPath,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.w600,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (_currentPath != '/')
                        TextButton.icon(
                          onPressed: _navigateUp,
                          icon: const Icon(Icons.arrow_upward_rounded, size: 16),
                          label: const Text('上一级'),
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),

          // 目录列表
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _errorMessage != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.error_outline_rounded,
                              size: 40, color: colorScheme.error),
                          const SizedBox(height: 12),
                          Text(_errorMessage!, textAlign: TextAlign.center),
                          const SizedBox(height: 12),
                          FilledButton.tonal(
                            onPressed: () => _loadDirectories(_currentPath),
                            child: const Text('重试'),
                          ),
                        ],
                      ),
                    ),
                  )
                : _directories.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.folder_open_rounded,
                            size: 48, color: colorScheme.outline),
                        const SizedBox(height: 8),
                        Text(
                          '当前目录下无子文件夹',
                          style: TextStyle(color: colorScheme.outline),
                        ),
                      ],
                    ),
                  )
                : ListView.builder(
                    itemCount: _directories.length,
                    itemBuilder: (ctx, index) {
                      final item = _directories[index];
                      return ListTile(
                        leading: const Icon(
                          Icons.folder_rounded,
                          color: Colors.amber,
                        ),
                        title: Text(item.name),
                        subtitle: Text(
                          item.path,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => _loadDirectories(item.path),
                      );
                    },
                  ),
          ),

          // 底部操作栏：选择当前目录
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: FilledButton(
                      onPressed: () => Navigator.of(context).pop(_currentPath),
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Text('选定当前目录 ($_currentPath)'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
