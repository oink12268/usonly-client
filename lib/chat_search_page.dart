import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:gal/gal.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'api_client.dart';
import 'api_endpoints.dart';
import 'utils/date_formatter.dart';
import 'widgets/app_input.dart';

// ─────────────────────────────────────────────
// 채팅 키워드 검색 결과 페이지
// ─────────────────────────────────────────────
class ChatSearchListPage extends StatefulWidget {
  final String uid;
  const ChatSearchListPage({super.key, required this.uid});

  @override
  State<ChatSearchListPage> createState() => _ChatSearchListPageState();
}

class _ChatSearchListPageState extends State<ChatSearchListPage> {
  static const int _pageSize = 30;

  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  List<dynamic> _results = [];
  bool _isLoading = false;
  bool _isLoadingMore = false;
  bool _hasMore = false;
  int _currentPage = 0;
  String _lastQuery = '';

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  void _onScroll() {
    if (_scrollController.position.pixels >=
            _scrollController.position.maxScrollExtent - 300 &&
        _hasMore &&
        !_isLoadingMore &&
        !_isLoading) {
      _loadMore();
    }
  }

  Future<void> _search(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _results = [];
        _hasMore = false;
      });
      return;
    }

    _lastQuery = trimmed;
    _currentPage = 0;
    setState(() => _isLoading = true);

    try {
      final response = await ApiClient.get(
        Uri.parse(
          ApiEndpoints.chatSearchQuery(trimmed, page: 0, size: _pageSize),
        ),
      );
      if (response.statusCode == 200) {
        final page = ApiClient.decodeBody(response) as List;
        setState(() {
          _results = page;
          _hasMore = page.length >= _pageSize;
        });
      }
    } catch (e) {
      debugPrint('Search error: $e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _loadMore() async {
    setState(() => _isLoadingMore = true);
    final nextPage = _currentPage + 1;
    try {
      final response = await ApiClient.get(
        Uri.parse(
          ApiEndpoints.chatSearchQuery(
            _lastQuery,
            page: nextPage,
            size: _pageSize,
          ),
        ),
      );
      if (response.statusCode == 200) {
        final more = ApiClient.decodeBody(response) as List;
        setState(() {
          _currentPage = nextPage;
          _results = [..._results, ...more];
          _hasMore = more.length >= _pageSize;
        });
      }
    } catch (e) {
      debugPrint('Search load more error: $e');
    } finally {
      setState(() => _isLoadingMore = false);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('채팅 검색'),
        backgroundColor: Theme.of(context).colorScheme.surface,
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
            child: TextField(
              controller: _controller,
              autofocus: true,
              textInputAction: TextInputAction.search,
              decoration: AppInput.decoration(
                context,
                hint: '검색어를 입력해주세요.',
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.arrow_upward_rounded, size: 20),
                  onPressed: () => _search(_controller.text),
                ),
                // 검색바는 알약 모양이 더 자연스러워 반경만 키운다.
                radius: 24,
                dense: true,
              ),
              onChanged: (val) {
                if (val.isEmpty) {
                  setState(() {
                    _results = [];
                    _hasMore = false;
                  });
                }
              },
              onSubmitted: _search,
            ),
          ),
          if (_controller.text.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _hasMore ? '${_results.length}개+' : '${_results.length}개',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
            ),
          Expanded(
            child: _isLoading
                ? Center(
                    child: CircularProgressIndicator(
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  )
                : _controller.text.isNotEmpty && _results.isEmpty
                ? Center(
                    child: Text(
                      '검색 결과가 없어',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  )
                : ListView.builder(
                    controller: _scrollController,
                    itemCount: _results.length + (_isLoadingMore ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (index >= _results.length) {
                        return Padding(
                          padding: const EdgeInsets.all(16),
                          child: Center(
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        );
                      }
                      final chat = _results[index];
                      final msg = (chat['message'] as String?) ?? '';
                      final isMe = chat['writerUid'] == widget.uid;
                      final createdAt = chat['created_at'] ?? chat['createdAt'];
                      return ListTile(
                        onTap: () {
                          final id = chat['id'];
                          if (id != null) Navigator.pop(context, id as int);
                        },
                        leading: CircleAvatar(
                          radius: 18,
                          backgroundColor: Theme.of(
                            context,
                          ).colorScheme.primary.withOpacity(0.15),
                          child: Icon(
                            isMe ? Icons.person : Icons.person_outline,
                            color: Theme.of(context).colorScheme.primary,
                            size: 18,
                          ),
                        ),
                        title: Text(
                          isMe ? '나' : '상대방',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        subtitle: Text(
                          msg,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13),
                        ),
                        trailing: Text(
                          DateFormatter.formatDateTime(createdAt),
                          style: TextStyle(
                            fontSize: 11,
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────
// 날짜별 채팅 달력 페이지
// ─────────────────────────────────────────────
class ChatCalendarPage extends StatefulWidget {
  final String uid;
  const ChatCalendarPage({super.key, required this.uid});

  @override
  State<ChatCalendarPage> createState() => _ChatCalendarPageState();
}

class _ChatCalendarPageState extends State<ChatCalendarPage> {
  late DateTime _focusedMonth;
  Map<String, int> _countByDate = {};
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _focusedMonth = DateTime.now();
    _fetchCalendarData();
  }

  Future<void> _fetchCalendarData() async {
    setState(() => _isLoading = true);
    try {
      final response = await ApiClient.get(
        Uri.parse(ApiEndpoints.chatCalendar),
      );
      if (response.statusCode == 200) {
        final List<dynamic> data = ApiClient.decodeBody(response) as List;
        setState(() {
          _countByDate = {
            for (final e in data)
              e['date'] as String: (e['count'] as num).toInt(),
          };
        });
      }
    } catch (e) {
      debugPrint('Calendar data error: $e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('날짜별 채팅'),
        backgroundColor: Theme.of(context).colorScheme.surface,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _fetchCalendarData,
          ),
        ],
      ),
      body: _isLoading && _countByDate.isEmpty
          ? Center(
              child: CircularProgressIndicator(
                color: Theme.of(context).colorScheme.primary,
              ),
            )
          : GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragEnd: (details) {
                if (details.primaryVelocity! < -500) {
                  setState(() {
                    _focusedMonth = DateTime(
                      _focusedMonth.year,
                      _focusedMonth.month + 1,
                    );
                  });
                } else if (details.primaryVelocity! > 500) {
                  setState(() {
                    _focusedMonth = DateTime(
                      _focusedMonth.year,
                      _focusedMonth.month - 1,
                    );
                  });
                }
              },
              child: Column(
                children: [
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.chevron_left),
                        onPressed: () => setState(() {
                          _focusedMonth = DateTime(
                            _focusedMonth.year,
                            _focusedMonth.month - 1,
                          );
                        }),
                      ),
                      Text(
                        '${_focusedMonth.year}년 ${_focusedMonth.month}월',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.chevron_right),
                        onPressed: () => setState(() {
                          _focusedMonth = DateTime(
                            _focusedMonth.year,
                            _focusedMonth.month + 1,
                          );
                        }),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Center(
                            child: Text(
                              '일',
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.red,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                        const Expanded(
                          child: Center(
                            child: Text('월', style: TextStyle(fontSize: 12)),
                          ),
                        ),
                        const Expanded(
                          child: Center(
                            child: Text('화', style: TextStyle(fontSize: 12)),
                          ),
                        ),
                        const Expanded(
                          child: Center(
                            child: Text('수', style: TextStyle(fontSize: 12)),
                          ),
                        ),
                        const Expanded(
                          child: Center(
                            child: Text('목', style: TextStyle(fontSize: 12)),
                          ),
                        ),
                        const Expanded(
                          child: Center(
                            child: Text('금', style: TextStyle(fontSize: 12)),
                          ),
                        ),
                        Expanded(
                          child: Center(
                            child: Text(
                              '토',
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.blue,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 4),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: _buildCalendarGrid(),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _buildCalendarGrid() {
    final firstDay = DateTime(_focusedMonth.year, _focusedMonth.month, 1);
    final lastDay = DateTime(_focusedMonth.year, _focusedMonth.month + 1, 0);
    final startWeekday = firstDay.weekday % 7;
    final today = DateTime.now();

    final cells = <Widget>[];

    for (int i = 0; i < startWeekday; i++) {
      cells.add(const SizedBox());
    }

    for (int day = 1; day <= lastDay.day; day++) {
      final date = DateTime(_focusedMonth.year, _focusedMonth.month, day);
      final dateStr = DateFormatter.formatDate(date);
      final count = _countByDate[dateStr] ?? 0;
      final isToday =
          date.year == today.year &&
          date.month == today.month &&
          date.day == today.day;
      final isSunday = date.weekday == DateTime.sunday;
      final isSaturday = date.weekday == DateTime.saturday;

      cells.add(
        GestureDetector(
          onTap: count > 0
              ? () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        ChatDayListPage(date: dateStr, uid: widget.uid),
                  ),
                )
              : null,
          child: Container(
            height: 60,
            decoration: BoxDecoration(
              border: isToday
                  ? Border.all(
                      color: Theme.of(context).colorScheme.primary,
                      width: 1.5,
                    )
                  : null,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  '$day',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: isToday ? FontWeight.bold : FontWeight.normal,
                    color: isSunday
                        ? Colors.red
                        : isSaturday
                        ? Colors.blue
                        : null,
                  ),
                ),
                if (count > 0) ...[
                  const SizedBox(height: 2),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primary,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '$count',
                      style: TextStyle(
                        fontSize: 10,
                        color: Theme.of(context).colorScheme.onPrimary,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    return GridView.count(
      crossAxisCount: 7,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      children: cells,
    );
  }
}

// ─────────────────────────────────────────────
// 특정 날짜의 채팅 리스트 페이지
// ─────────────────────────────────────────────
class ChatDayListPage extends StatefulWidget {
  final String date;
  final String uid;
  const ChatDayListPage({super.key, required this.date, required this.uid});

  @override
  State<ChatDayListPage> createState() => _ChatDayListPageState();
}

class _ChatDayListPageState extends State<ChatDayListPage> {
  List<dynamic> _chats = [];
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _fetchDayChats();
  }

  Future<void> _fetchDayChats() async {
    setState(() => _isLoading = true);
    try {
      final response = await ApiClient.get(
        Uri.parse(ApiEndpoints.chatsByDateQuery(widget.date)),
      );
      if (response.statusCode == 200) {
        setState(() {
          _chats = ApiClient.decodeBody(response) as List;
        });
      }
    } catch (e) {
      debugPrint('Day chats error: $e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.date),
        backgroundColor: Theme.of(context).colorScheme.surface,
      ),
      body: _isLoading
          ? Center(
              child: CircularProgressIndicator(
                color: Theme.of(context).colorScheme.primary,
              ),
            )
          : ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
              itemCount: _chats.length,
              itemBuilder: (context, index) {
                final chat = _chats[index];
                final msg = (chat['message'] as String?) ?? '';
                final isMe = chat['writerUid'] == widget.uid;
                final createdAt = chat['created_at'] ?? chat['createdAt'];
                final isImage = msg.startsWith('IMAGE:');
                final content = isImage ? msg.replaceFirst('IMAGE:', '') : msg;

                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    mainAxisAlignment: isMe
                        ? MainAxisAlignment.end
                        : MainAxisAlignment.start,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      if (!isMe)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: CircleAvatar(
                            radius: 16,
                            backgroundColor: Theme.of(
                              context,
                            ).colorScheme.surfaceContainerHighest,
                            child: Icon(
                              Icons.person,
                              size: 16,
                              color: Theme.of(context).colorScheme.onSurface,
                            ),
                          ),
                        ),
                      if (isMe)
                        Padding(
                          padding: const EdgeInsets.only(right: 4, bottom: 2),
                          child: Text(
                            DateFormatter.formatTime(createdAt),
                            style: TextStyle(
                              fontSize: 10,
                              color: Theme.of(
                                context,
                              ).colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: MediaQuery.of(context).size.width * 0.6,
                        ),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: isMe
                                ? Theme.of(context).colorScheme.primary
                                : Theme.of(context).colorScheme.surface,
                            borderRadius: BorderRadius.only(
                              topLeft: const Radius.circular(15),
                              topRight: const Radius.circular(15),
                              bottomLeft: isMe
                                  ? const Radius.circular(15)
                                  : const Radius.circular(0),
                              bottomRight: isMe
                                  ? const Radius.circular(0)
                                  : const Radius.circular(15),
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withOpacity(0.05),
                                blurRadius: 1,
                                offset: const Offset(1, 1),
                              ),
                            ],
                          ),
                          child: isImage
                              ? CachedNetworkImage(
                                  imageUrl: content,
                                  width: 150,
                                  height: 150,
                                  fit: BoxFit.cover,
                                )
                              : Text(
                                  content,
                                  style: TextStyle(
                                    fontSize: 15,
                                    color: isMe
                                        ? Theme.of(
                                            context,
                                          ).colorScheme.onPrimary
                                        : Theme.of(
                                            context,
                                          ).colorScheme.onSurface,
                                  ),
                                ),
                        ),
                      ),
                      if (!isMe)
                        Padding(
                          padding: const EdgeInsets.only(left: 4, bottom: 2),
                          child: Text(
                            DateFormatter.formatTime(createdAt),
                            style: TextStyle(
                              fontSize: 10,
                              color: Theme.of(
                                context,
                              ).colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}

// ─────────────────────────────────────────────
// 전체화면 이미지 뷰어 (슬라이드 갤러리)
// ─────────────────────────────────────────────
class FullScreenImageView extends StatefulWidget {
  final List<String> imageUrls;
  final int initialIndex;

  /// imageUrls와 같은 길이로, 각 사진이 전송된 시각(ISO 문자열). 정보 패널의 "날짜"에 쓰임.
  final List<String?>? createdAts;

  const FullScreenImageView({
    super.key,
    required this.imageUrls,
    this.initialIndex = 0,
    this.createdAts,
  });

  /// 단일 이미지용 편의 생성자
  factory FullScreenImageView.single({Key? key, required String imageUrl}) {
    return FullScreenImageView(
      key: key,
      imageUrls: [imageUrl],
      initialIndex: 0,
    );
  }

  @override
  State<FullScreenImageView> createState() => _FullScreenImageViewState();
}

class _FullScreenImageViewState extends State<FullScreenImageView> {
  late final PageController _pageController;
  late int _currentIndex;
  bool _isDownloading = false;
  bool _showUI = true;

  // url별 캐시: 중복 요청 방지 (정보 패널을 다시 열거나 사진을 오갈 때 재사용)
  final Map<String, int?> _sizeCache = {};
  final Map<String, Size?> _dimensionCache = {};

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex;
    _pageController = PageController(initialPage: widget.initialIndex);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _downloadImage() async {
    final url = widget.imageUrls[_currentIndex];
    final filename = url.split('/').last.split('?').first;
    setState(() => _isDownloading = true);
    try {
      if (defaultTargetPlatform == TargetPlatform.windows) {
        final downloadsPath =
            '${Platform.environment['USERPROFILE']}\\Downloads\\$filename';
        final response = await http.get(Uri.parse(url));
        await File(downloadsPath).writeAsBytes(response.bodyBytes);
        if (mounted)
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('다운로드 완료 (Downloads 폴더)')),
          );
      } else if (defaultTargetPlatform == TargetPlatform.macOS) {
        final downloadsDir = await getDownloadsDirectory();
        final filePath = '${downloadsDir!.path}/$filename';
        final response = await http.get(Uri.parse(url));
        await File(filePath).writeAsBytes(response.bodyBytes);
        if (mounted)
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('다운로드 완료 (Downloads 폴더)')),
          );
      } else {
        if (!await Gal.hasAccess(toAlbum: true))
          await Gal.requestAccess(toAlbum: true);
        final response = await http.get(Uri.parse(url));
        await Gal.putImageBytes(response.bodyBytes, album: 'UsOnly');
        if (mounted)
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('갤러리에 저장되었습니다')));
      }
    } catch (e) {
      debugPrint('이미지 저장 오류: $e');
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('저장 실패: $e')));
    } finally {
      if (mounted) setState(() => _isDownloading = false);
    }
  }

  Future<int?> _fetchFileSize(String url) async {
    if (_sizeCache.containsKey(url)) return _sizeCache[url];
    try {
      final res = await http.head(Uri.parse(url));
      final len = res.headers['content-length'];
      final size = len != null ? int.tryParse(len) : null;
      _sizeCache[url] = size;
      return size;
    } catch (_) {
      _sizeCache[url] = null;
      return null;
    }
  }

  Future<Size?> _fetchDimensions(String url) async {
    if (_dimensionCache.containsKey(url)) return _dimensionCache[url];
    final completer = Completer<Size?>();
    final stream = CachedNetworkImageProvider(
      url,
    ).resolve(const ImageConfiguration());
    late ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        if (!completer.isCompleted) {
          completer.complete(
            Size(info.image.width.toDouble(), info.image.height.toDouble()),
          );
        }
        stream.removeListener(listener);
      },
      onError: (error, stackTrace) {
        if (!completer.isCompleted) completer.complete(null);
        stream.removeListener(listener);
      },
    );
    stream.addListener(listener);
    final size = await completer.future;
    _dimensionCache[url] = size;
    return size;
  }

  String _formatBytes(int? bytes) {
    if (bytes == null) return '알 수 없음';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 56,
            child: Text(
              label,
              style: const TextStyle(color: Colors.white54, fontSize: 13),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(color: Colors.white, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  void _showImageInfo() {
    final url = widget.imageUrls[_currentIndex];
    final createdAts = widget.createdAts;
    final createdAt = (createdAts != null && _currentIndex < createdAts.length)
        ? createdAts[_currentIndex]
        : null;
    final fileName = url.split('/').last.split('?').first;

    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1C1C1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        return SafeArea(
          child: FutureBuilder<List<dynamic>>(
            future: Future.wait([_fetchFileSize(url), _fetchDimensions(url)]),
            builder: (context, snapshot) {
              final loading = snapshot.connectionState != ConnectionState.done;
              final size = snapshot.hasData ? snapshot.data![0] as int? : null;
              final dimension = snapshot.hasData
                  ? snapshot.data![1] as Size?
                  : null;
              return Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '사진 정보',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 16),
                    _infoRow(
                      '날짜',
                      createdAt != null
                          ? DateFormatter.formatFullDateTime(createdAt)
                          : '알 수 없음',
                    ),
                    _infoRow('파일명', fileName),
                    _infoRow('용량', loading ? '불러오는 중...' : _formatBytes(size)),
                    _infoRow(
                      '해상도',
                      loading
                          ? '불러오는 중...'
                          : (dimension != null
                                ? '${dimension.width.toInt()} x ${dimension.height.toInt()}'
                                : '알 수 없음'),
                    ),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.imageUrls.length;
    return Scaffold(
      backgroundColor: Colors.black,
      extendBodyBehindAppBar: true,
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(kToolbarHeight),
        child: AnimatedOpacity(
          opacity: _showUI ? 1.0 : 0.0,
          duration: const Duration(milliseconds: 200),
          child: IgnorePointer(
            ignoring: !_showUI,
            child: AppBar(
              backgroundColor: Colors.black,
              iconTheme: const IconThemeData(color: Colors.white),
              elevation: 0,
              title: total > 1
                  ? Text(
                      '${_currentIndex + 1} / $total',
                      style: const TextStyle(color: Colors.white, fontSize: 14),
                    )
                  : null,
              centerTitle: true,
              actions: [
                IconButton(
                  icon: const Icon(Icons.info_outline, color: Colors.white),
                  onPressed: _showImageInfo,
                ),
                _isDownloading
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            color: Colors.white,
                            strokeWidth: 2,
                          ),
                        ),
                      )
                    : IconButton(
                        icon: const Icon(
                          Icons.download_outlined,
                          color: Colors.white,
                        ),
                        onPressed: _downloadImage,
                      ),
              ],
            ),
          ),
        ),
      ),
      body: GestureDetector(
        onTap: () => setState(() => _showUI = !_showUI),
        child: PageView.builder(
          controller: _pageController,
          itemCount: total,
          onPageChanged: (i) => setState(() => _currentIndex = i),
          itemBuilder: (context, index) {
            return InteractiveViewer(
              minScale: 0.5,
              maxScale: 4.0,
              child: Center(
                child: CachedNetworkImage(
                  imageUrl: widget.imageUrls[index],
                  fit: BoxFit.contain,
                  placeholder: (context, url) =>
                      const CircularProgressIndicator(color: Colors.white),
                  errorWidget: (context, url, error) =>
                      const Icon(Icons.error, color: Colors.white),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
