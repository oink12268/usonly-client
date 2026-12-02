import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:stomp_dart_client/stomp_dart_client.dart'; // 소켓 라이브러리
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart'; // RenderAbstractViewport (검색 결과 스크롤 보정)
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'api_client.dart';
import 'api_endpoints.dart';
import 'fcm_service.dart';
import 'share_intent_service.dart';
import 'utils/platform_support.dart';
import 'chat_media_page.dart';
import 'chat_search_page.dart';
import 'utils/date_formatter.dart';
import 'widgets/chat_bubble.dart';
import 'widgets/chat_search_toolbar.dart';
import 'widgets/chat_typing_indicator.dart';
import 'widgets/chat_reply_preview.dart';
import 'widgets/chat_input_bar.dart';
import 'package:super_clipboard/super_clipboard.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'widgets/app_input.dart';

class ChatPage extends StatefulWidget {
  final String uid; // 내 아이디
  final int? coupleId; // 실시간 이벤트가 커플별 토픽으로 오므로 구독에 필요
  const ChatPage({super.key, required this.uid, this.coupleId});

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  // 텍스트 입력 및 스크롤 제어기
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  final FocusNode _focusNode = FocusNode();
  // 포커스 상태 (ValueNotifier: setState 없이 하트 아이콘만 업데이트 → 키보드 뜰 때 전체 rebuild 방지)
  final ValueNotifier<bool> _focusNotifier = ValueNotifier(false);
  // 채팅 데이터 담을 리스트
  List<dynamic> _chats = [];

  // 앱 포그라운드 여부 (백그라운드에서 WebSocket 수신 시 chatRead 호출 방지)
  bool _isAppInForeground = true;

  // 소켓 클라이언트 객체
  StompClient? stompClient;
  bool _isConnecting = false;
  Timer? _reconnectTimer;
  // 연결 중 전송 시도한 메시지 큐 (연결 완료 시 일괄 전송)
  final List<Map<String, dynamic>> _pendingMessages = [];

  // 내가 수정 중인 메시지 ID 집합 — WebSocket echo로 인한 이중 업데이트 방지
  final Set<int> _pendingEditIds = {};

  // 답장 관련 상태
  Map<String, dynamic>? _replyTarget;
  bool _isUploadingImage = false;
  String _uploadProgress = '';

  // 타이핑 인디케이터 상태 (ValueNotifier: setState 없이 해당 위젯만 업데이트 → 키보드 유지)
  final ValueNotifier<bool> _partnerTypingNotifier = ValueNotifier(false);
  Timer? _typingTimer;
  Timer? _partnerTypingTimer;

  // 페이지네이션 상태
  bool _hasMore = true;
  bool _isLoadingMore = false;
  bool _hasNewer = false; // 답장 이동 후 최신 방향으로 더 불러올 메시지 존재 여부
  bool _isLoadingNewer = false;

  // 채팅 검색 메뉴 표시 상태
  bool _showChatSearchMenu = false;

  // 과거 메시지로 스크롤해 올라갔을 때 "맨 아래로" 버튼 표시 여부
  bool _showScrollToBottomButton = false;

  // 검색 결과에서 이동한 메시지 하이라이트
  int? _highlightedMessageId;
  // 답장 이동 시 해당 아이템을 화면 중앙으로 스크롤하기 위한 GlobalKey
  final GlobalKey _targetMessageKey = GlobalKey();
  // 타겟 메시지로 점프하는 중 여부 — 이때 발생하는 스크롤로 추가 로딩이 트리거되면
  // 리스트 앞뒤에 아이템이 붙어 타겟 위치가 밀리므로 _onScroll에서 무시한다.
  bool _isJumpingToMessage = false;
  // 점프 직후 짧게 타겟 위치를 재보정하는 타이머 (늦게 확정되는 버블 높이 흡수용)
  Timer? _targetCenterTimer;
  // 이동한 메시지를 하이라이트하고 위치를 보정해주는 시간.
  // 보정은 _targetMessageKey가 붙어 있는 동안(= 하이라이트 중)에만 가능하므로 둘은 같아야 한다.
  static const Duration _targetFocusDuration = Duration(milliseconds: 2500);

  // 전송 버튼 애니메이션
  late AnimationController _sendAnimController;
  late Animation<double> _sendScaleAnim;

  // 전송 실패 감지 타이머 (8초 내 소켓 연결 안 되면 failed로 전환)
  Timer? _sendFailTimer;

  // STOMP ERROR 안내를 세션당 한 번만 띄우기 위한 플래그 (재연결마다 스낵바 도배 방지)
  bool _stompErrorNotified = false;

  // uid → 닉네임 / 프로필 이미지 캐시
  final Map<String, String> _nicknameCache = {};
  final Map<String, String?> _profileImageCache = {};

  // 쿠폰으로 저장된 이미지 URL 세트 (채팅 말풍선 배지용)
  Set<String> _couponImageUrls = {};

  final String socketUrl = ApiEndpoints.wsUrl;
  final String httpUrl = ApiEndpoints.chats;

  StreamSubscription<SharedContent>? _shareSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sendAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 120),
    );
    _sendScaleAnim =
        TweenSequence<double>([
          TweenSequenceItem(tween: Tween(begin: 1.0, end: 1.35), weight: 40),
          TweenSequenceItem(tween: Tween(begin: 1.35, end: 0.85), weight: 30),
          TweenSequenceItem(tween: Tween(begin: 0.85, end: 1.0), weight: 30),
        ]).animate(
          CurvedAnimation(parent: _sendAnimController, curve: Curves.easeOut),
        );
    // 채팅 화면 진입: 포그라운드 알림 억제 + 기존 알림/배지 소거 + 다른 기기 알림 동기화
    FcmService().setChatActive(true);
    FcmService().clearChatNotifications();
    ApiClient.post(Uri.parse(ApiEndpoints.chatRead)).catchError((_) {});
    // 1. 방에 들어오자마자 지난 대화 기록 가져오기 (HTTP)
    _fetchHistory();
    // 2. 소켓 연결 시작 (전화기 들기)
    _connectSocket();
    // 3. 쿠폰 이미지 URL 로드 (말풍선 배지용)
    _fetchCouponImageUrls();

    _scrollController.addListener(_onScroll);

    // 앱이 종료 상태에서 공유 인텐트로 열린 경우 (cold start)
    WidgetsBinding.instance.addPostFrameCallback((_) => _handlePendingShare());
    // 앱이 이미 떠 있는 상태에서 공유가 들어온 경우 (warm start / onNewIntent)
    // ChatPage는 IndexedStack에 한 번만 생성되므로 initState만으로는 처리되지 않음
    _shareSub = ShareIntentService().stream.listen((_) {
      if (mounted) _handlePendingShare();
    });

    _focusNode.addListener(() {
      if (!mounted || !_focusNode.hasFocus) return;
      // 키보드 애니메이션이 끝난 뒤 1회만 스크롤
      Future.delayed(const Duration(milliseconds: 350), () {
        if (mounted && _focusNode.hasFocus) _scrollToBottom();
      });
    });
  }

  // 앱이 포그라운드로 돌아올 때 채팅 새로고침 + 소켓 재연결
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _isAppInForeground = true;
      // 채팅 화면으로 복귀: 알림/배지 소거 + 읽음 처리
      FcmService().clearChatNotifications();
      ApiClient.post(Uri.parse(ApiEndpoints.chatRead)).catchError((_) {});
      _fetchHistory();
      // 기존 소켓 끊고 재연결
      _reconnectTimer?.cancel();
      stompClient?.deactivate();
      stompClient = null;
      _isConnecting = false;
      _connectSocket();
    } else if (state == AppLifecycleState.paused) {
      _isAppInForeground = false;
      // 홈버튼으로 백그라운드 전환 시 clear_chat FCM 발송 (본인 기기 배지 소거)
      ApiClient.post(Uri.parse(ApiEndpoints.chatRead)).catchError((_) {});
      // 입력창이 포커스를 유지한 채 백그라운드로 가면, 복귀 시 OS가 키보드를
      // 다시 띄우려다 바로 내려버리면서 그 자리에 검은 빈 공간이 남는 문제가 있었음.
      // 백그라운드 진입 시 포커스를 미리 해제해 복귀 시 키보드가 아예 안 뜨게 함.
      _focusNode.unfocus();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _shareSub?.cancel();
    // 채팅 화면 이탈: 포그라운드 알림 억제 해제 + 읽음 처리 (뒤로가기)
    FcmService().setChatActive(false);
    ApiClient.post(Uri.parse(ApiEndpoints.chatRead)).catchError((_) {});
    // 방 나가면 소켓 끊기 (필수)
    stompClient?.deactivate();
    _reconnectTimer?.cancel();
    _typingTimer?.cancel();
    _partnerTypingTimer?.cancel();
    _sendFailTimer?.cancel();
    _targetCenterTimer?.cancel();
    _partnerTypingNotifier.dispose();
    _focusNotifier.dispose();
    _controller.dispose();
    _scrollController.dispose();
    _focusNode.dispose();
    _sendAnimController.dispose();
    super.dispose();
  }

  // --- [멤버 정보 조회: 닉네임 + 프로필 이미지] ---
  Future<void> _getNickname(String uid) async {
    if (_nicknameCache.containsKey(uid)) return;
    try {
      final response = await ApiClient.get(
        Uri.parse(ApiEndpoints.memberInfo(uid)),
      );
      if (response.statusCode == 200) {
        final data = ApiClient.decodeBody(response) as Map<String, dynamic>;
        _nicknameCache[uid] = data['nickname'] ?? uid.substring(0, 4);
        _profileImageCache[uid] = data['profileImageUrl'];
      }
    } catch (e) {
      debugPrint("멤버 정보 조회 실패: $e");
      _nicknameCache[uid] = uid.substring(0, 4);
    }
  }

  // 스크롤 맨 위 도달 시 이전 메시지 추가 로드
  // (reverse: true 이므로 pixels가 maxScrollExtent에 가까울 때 = 화면 맨 위)
  void _onScroll() {
    // 검색 결과로 점프하는 동안의 스크롤은 무시 (추가 로딩이 타겟 위치를 밀어냄)
    if (_isJumpingToMessage) return;
    // 맨 위 → 오래된 메시지 로드 (reverse: true 이므로 maxScrollExtent = 화면 맨 위)
    if (_scrollController.position.pixels >=
            _scrollController.position.maxScrollExtent - 50 &&
        _hasMore &&
        !_isLoadingMore) {
      _loadMore();
    }
    // 맨 아래 → 최신 메시지 로드 (답장 이동 후 _hasNewer = true인 경우)
    if (_scrollController.hasClients &&
        _scrollController.position.pixels <= 50 &&
        _hasNewer &&
        !_isLoadingNewer) {
      _loadNewer();
    }
    // 맨 아래에서 일정 거리 이상 벗어나면 "맨 아래로" 버튼 표시
    final shouldShow = _scrollController.position.pixels > 400;
    if (shouldShow != _showScrollToBottomButton) {
      setState(() => _showScrollToBottomButton = shouldShow);
    }
  }

  Future<void> _fetchCouponImageUrls() async {
    try {
      final res = await ApiClient.get(Uri.parse(ApiEndpoints.coupons));
      if (!mounted) return;
      if (res.statusCode == 200) {
        final raw = ApiClient.decodeBody(res);
        if (raw is List) {
          final list = raw.cast<Map<String, dynamic>>();
          final urls = list
              .map((c) => c['imageUrl'] as String?)
              .whereType<String>()
              .toSet();
          if (mounted) setState(() => _couponImageUrls = urls);
        }
      }
    } catch (_) {}
  }

  // --- [1] 지난 대화 로딩 (HTTP GET, 최신 50개) ---
  Future<void> _fetchHistory() async {
    try {
      final response = await ApiClient.get(Uri.parse('$httpUrl?size=50'));
      if (response.statusCode == 200) {
        final chats = ApiClient.decodeBody(response) as List;
        setState(() {
          _chats = chats;
          _hasMore = chats.length >= 50;
          _hasNewer = false;
        });

        // 상대방 닉네임 병렬 조회
        final partnerUids = chats
            .map((c) => c['writerUid']?.toString() ?? '')
            .where((uid) => uid.isNotEmpty && uid != widget.uid)
            .toSet();
        if (partnerUids.isNotEmpty) {
          await Future.wait(partnerUids.map((uid) => _getNickname(uid)));
          setState(() {});
        }

        // 로딩 끝나면 스크롤 맨 아래로
        _scrollToBottom();
      }
    } catch (e) {
      debugPrint("❌ 지난 대화 로딩 실패: $e");
    }
  }

  // 이전 메시지 추가 로드 (스크롤 위로 올릴 때)
  Future<void> _loadMore() async {
    if (_chats.isEmpty) return;
    final firstId = _chats.first['id'];
    if (firstId == null) return;

    setState(() => _isLoadingMore = true);
    try {
      final response = await ApiClient.get(
        Uri.parse('$httpUrl?before=$firstId&size=50'),
      );
      if (response.statusCode == 200) {
        final older = ApiClient.decodeBody(response) as List;

        // 새로 로드한 메시지의 닉네임 병렬 조회
        final partnerUids = older
            .map((c) => c['writerUid']?.toString() ?? '')
            .where(
              (uid) =>
                  uid.isNotEmpty &&
                  uid != widget.uid &&
                  !_nicknameCache.containsKey(uid),
            )
            .toSet();
        if (partnerUids.isNotEmpty) {
          await Future.wait(partnerUids.map((uid) => _getNickname(uid)));
        }

        // reverse: true ListView에서는 앞에 아이템 추가 시 기존 아이템의
        // 시각적 위치가 변하지 않으므로 스크롤 보정 불필요
        setState(() {
          _chats = [...older, ..._chats];
          _hasMore = older.length >= 50;
        });
      }
    } catch (e) {
      debugPrint("❌ 이전 메시지 로딩 실패: $e");
    } finally {
      setState(() => _isLoadingMore = false);
    }
  }

  // 최신 방향 메시지 추가 로드 (답장 이동 후 아래로 스크롤할 때)
  Future<void> _loadNewer() async {
    if (_chats.isEmpty) return;
    final lastId = _chats.last['id'];
    if (lastId == null) return;

    setState(() => _isLoadingNewer = true);
    try {
      final response = await ApiClient.get(
        Uri.parse('$httpUrl?after=$lastId&size=50'),
      );
      if (response.statusCode == 200) {
        final newer = ApiClient.decodeBody(response) as List;

        final partnerUids = newer
            .map((c) => c['writerUid']?.toString() ?? '')
            .where(
              (uid) =>
                  uid.isNotEmpty &&
                  uid != widget.uid &&
                  !_nicknameCache.containsKey(uid),
            )
            .toSet();
        if (partnerUids.isNotEmpty) {
          await Future.wait(partnerUids.map((uid) => _getNickname(uid)));
        }

        setState(() {
          // 중복 방지 (웹소켓으로 이미 받은 메시지 제외)
          final existingIds = _chats.map((c) => c['id']).toSet();
          final unique = newer
              .where((c) => !existingIds.contains(c['id']))
              .toList();
          _chats = [..._chats, ...unique];
          _hasNewer = newer.length >= 50;
        });
      }
    } catch (e) {
      debugPrint('최신 메시지 로딩 실패: $e');
    } finally {
      setState(() => _isLoadingNewer = false);
    }
  }

  // --- [2] 소켓 연결 및 구독 (WebSocket) ---
  void _connectSocket() async {
    if (_isConnecting) return;
    // 서버가 커플별 토픽(/sub/chat/{coupleId})으로만 브로드캐스트하고, 그 외 목적지 구독은
    // 서버에서 거부한다. coupleId가 없으면 커플 연결 자체가 안 된 상태라 채팅도 성립 안 함.
    final coupleId = widget.coupleId;
    if (coupleId == null) {
      debugPrint('⚠️ coupleId 없음 — 채팅 소켓 연결 생략');
      return;
    }
    _isConnecting = true;
    final connectHeaders = await ApiClient.stompHeaders();
    if (!mounted) {
      _isConnecting = false;
      return;
    }
    stompClient = StompClient(
      config: StompConfig(
        url: socketUrl,
        stompConnectHeaders: connectHeaders,
        onConnect: (StompFrame frame) {
          debugPrint("✅ 소켓 연결 성공!");
          _isConnecting = false;
          _sendFailTimer?.cancel();
          _sendFailTimer = null;
          // 연결 대기 중 쌓인 메시지 전송
          if (_pendingMessages.isNotEmpty) {
            final toSend = List<Map<String, dynamic>>.from(_pendingMessages);
            _pendingMessages.clear();
            for (final payload in toSend) {
              stompClient!.send(
                destination: '/pub/chat',
                body: jsonEncode(payload),
              );
            }
            // optimistic 메시지 제거: 서버 에코가 곧 실제 메시지로 추가됨
            if (mounted) {
              setState(() {
                _chats.removeWhere(
                  (c) => c['_status'] == 'pending' || c['_status'] == 'failed',
                );
              });
            }
          }

          // 타이핑 이벤트 구독
          stompClient!.subscribe(
            destination: '/sub/chat/typing/$coupleId',
            callback: (StompFrame frame) {
              if (frame.body != null) {
                final data = jsonDecode(frame.body!);
                if (data['writerUid'] != widget.uid) {
                  // setState 대신 notifier만 업데이트 → 전체 리빌드 없음 → 키보드 유지
                  _partnerTypingNotifier.value = data['typing'] == true;
                  _partnerTypingTimer?.cancel();
                  if (data['typing'] == true) {
                    _partnerTypingTimer = Timer(const Duration(seconds: 3), () {
                      _partnerTypingNotifier.value = false;
                    });
                  }
                }
              }
            },
          );

          // 채팅 삭제 이벤트 구독
          stompClient!.subscribe(
            destination: '/sub/chat/delete/$coupleId',
            callback: (StompFrame frame) {
              if (frame.body != null) {
                final data = jsonDecode(frame.body!);
                final deletedId = data['id'];
                setState(() {
                  _chats.removeWhere((c) => c['id'] == deletedId);
                });
              }
            },
          );

          stompClient!.subscribe(
            destination: '/sub/chat/edit/$coupleId',
            callback: (StompFrame frame) {
              if (frame.body == null) return;
              final data = jsonDecode(frame.body!) as Map<String, dynamic>;
              final editedId = (data['id'] as num).toInt();
              final newMessage = data['message'] as String?;
              if (newMessage == null) return;
              if (_pendingEditIds.remove(editedId))
                return; // 내가 보낸 수정 — 이미 optimistic update 적용됨
              final idx = _chats.indexWhere(
                (c) => (c['id'] as num?)?.toInt() == editedId,
              );
              if (idx == -1) return;
              setState(() {
                (_chats[idx] as Map<String, dynamic>)['message'] = newMessage;
              });
            },
          );

          // 구독(Subscribe): 서버가 '/sub/chat/{coupleId}'로 뭐 보내면 내가 낚아챔
          stompClient!.subscribe(
            destination: '/sub/chat/$coupleId',
            callback: (StompFrame frame) async {
              if (frame.body != null) {
                // 받은 메시지를 JSON으로 변환
                var newChat = jsonDecode(frame.body!);

                // [FIX #6] 중복 메시지 방지: 재연결 시 소켓 중복 수신 차단
                final newId = newChat['id'];
                if (newId != null && _chats.any((c) => c['id'] == newId))
                  return;

                // 새 메시지 작성자 닉네임 조회
                final uid = newChat['writerUid']?.toString() ?? '';
                if (uid.isNotEmpty &&
                    uid != widget.uid &&
                    !_nicknameCache.containsKey(uid)) {
                  await _getNickname(uid);
                }

                // 포그라운드일 때만 읽음 처리 (백그라운드에서 호출하면 서버가
                // clear_chat FCM을 전송해 방금 뜬 알림이 즉시 사라지는 문제 발생)
                if (uid != widget.uid && _isAppInForeground) {
                  ApiClient.post(
                    Uri.parse(ApiEndpoints.chatRead),
                  ).catchError((_) {});
                }

                // 화면 갱신: 리스트에 추가하고 스크롤 내리기
                setState(() {
                  // 내 메시지 에코가 돌아오면 matching pending 항목 제거
                  if (uid == widget.uid) {
                    final msg = newChat['message']?.toString() ?? '';
                    final idx = _chats.indexWhere(
                      (c) =>
                          (c['_status'] == 'pending' ||
                              c['_status'] == 'failed') &&
                          c['message']?.toString() == msg &&
                          c['writerUid']?.toString() == uid,
                    );
                    if (idx != -1) _chats.removeAt(idx);
                  }
                  _chats.add(newChat);
                });
                _scrollToBottom();
              }
            },
          );
        },
        onWebSocketError: (dynamic error) {
          debugPrint("🚨 소켓 에러: $error");
          _isConnecting = false;
          _scheduleReconnect();
        },
        // 서버가 SUBSCRIBE/SEND를 거부하면 ERROR 프레임만 오고 소켓은 그대로 살아있다.
        // 이걸 안 잡으면 "전송은 되는데 화면만 안 갱신되는" 상태가 로그도 없이 방치된다.
        onStompError: (StompFrame frame) {
          final reason = frame.headers['message'] ?? frame.body ?? '알 수 없는 오류';
          debugPrint("🚨 STOMP 에러: $reason / body=${frame.body}");
          if (!mounted || _stompErrorNotified) return;
          _stompErrorNotified = true;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('실시간 연결에 문제가 있어 새 메시지가 자동으로 표시되지 않을 수 있습니다.'),
            ),
          );
        },
        onDisconnect: (StompFrame frame) {
          debugPrint("🔌 소켓 연결 끊김, 재연결 예약...");
          _isConnecting = false;
          _scheduleReconnect();
        },
      ),
    );

    // 연결 활성화
    stompClient!.activate();
  }

  // --- 소켓 재연결 ---
  void _scheduleReconnect() {
    if (!mounted) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      if (stompClient == null || !stompClient!.connected) {
        debugPrint("🔄 소켓 재연결 시도...");
        stompClient?.deactivate();
        stompClient = null;
        _connectSocket();
      }
    });
  }

  // --- 타이핑 이벤트 전송 ---
  void _onTypingChanged(String text) {
    if (text.isNotEmpty) {
      _sendTypingEvent(true);
      _typingTimer?.cancel();
      _typingTimer = Timer(
        const Duration(seconds: 2),
        () => _sendTypingEvent(false),
      );
    } else {
      _sendTypingEvent(false);
    }
  }

  void _sendTypingEvent(bool isTyping) {
    if (stompClient == null || !stompClient!.connected) return;
    stompClient!.send(
      destination: '/pub/chat/typing',
      body: jsonEncode({'writerUid': widget.uid, 'typing': isTyping}),
    );
  }

  // --- [3] 메시지 전송 (Publish) ---
  void _sendMessage() {
    if (_controller.text.isEmpty) return;

    final payload = {'message': _controller.text, 'writerUid': widget.uid};

    // 답장 정보가 있으면 같이 보냄
    if (_replyTarget != null) {
      payload['replyToId'] = _replyTarget!['id']?.toString() ?? '0';
      payload['replyToMessage'] = _replyTarget!['message']?.toString() ?? '';
      payload['replyToUid'] = _replyTarget!['writerUid']?.toString() ?? '';
    }

    // 연결 안 됐을 때: optimistic 메시지 추가 후 재연결 시도F
    if (stompClient == null || !stompClient!.connected) {
      final localId = 'local_${DateTime.now().millisecondsSinceEpoch}';
      final optimistic = {
        ...Map<String, dynamic>.from(payload),
        'id': localId,
        'created_at': DateTime.now().toIso8601String(),
        'createdAt': DateTime.now().toIso8601String(),
        '_status': 'pending',
      };
      _pendingMessages.add(Map<String, dynamic>.from(payload));
      setState(() => _chats.add(optimistic));
      _scrollToBottom();
      _scheduleReconnect();
      // 8초 내 연결 안 되면 실패로 표시
      _sendFailTimer ??= Timer(
        const Duration(seconds: 8),
        _markPendingAsFailed,
      );
      _controller.clear();
      _cancelReply();
      _focusNode.requestFocus();
      return;
    }
    stompClient!.send(
      destination: '/pub/chat', // Controller의 @MessageMapping 주소
      body: jsonEncode(payload),
    );

    _controller.clear(); // 입력창 비우기
    _sendTypingEvent(false); // 타이핑 상태 해제
    _typingTimer?.cancel();
    _cancelReply(); // 답장 상태 초기화
    _focusNode.requestFocus(); // 전송 후 포커스 유지
  }

  // pending 메시지들을 failed 상태로 전환 (8초 타임아웃)
  void _markPendingAsFailed() {
    _sendFailTimer = null;
    if (!mounted) return;
    setState(() {
      for (int i = 0; i < _chats.length; i++) {
        if (_chats[i]['_status'] == 'pending') {
          _chats[i] = Map<String, dynamic>.from(_chats[i])
            ..['_status'] = 'failed';
        }
      }
    });
  }

  // 실패한 메시지 재전송 시도
  void _retryFailedMessage(Map<String, dynamic> failedChat) {
    setState(() {
      final idx = _chats.indexWhere((c) => c['id'] == failedChat['id']);
      if (idx != -1) {
        _chats[idx] = Map<String, dynamic>.from(_chats[idx])
          ..['_status'] = 'pending';
      }
    });
    _scheduleReconnect();
    _sendFailTimer?.cancel();
    _sendFailTimer = Timer(const Duration(seconds: 8), _markPendingAsFailed);
  }

  void _showAttachmentSheet() {
    showModalBottomSheet(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library),
              title: const Text('갤러리'),
              onTap: () {
                Navigator.pop(context);
                _pickAndUploadMultipleImages();
              },
            ),
            // 데스크톱은 image_picker 카메라 소스를 지원하지 않아 항목 자체를 숨긴다
            if (supportsCamera)
              ListTile(
                leading: const Icon(Icons.camera_alt),
                title: const Text('카메라'),
                onTap: () {
                  Navigator.pop(context);
                  _pickAndUploadImage(ImageSource.camera);
                },
              ),
            ListTile(
              leading: const Icon(Icons.attach_file),
              title: const Text('파일 첨부'),
              onTap: () {
                Navigator.pop(context);
                _pickAndUploadFile();
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickAndUploadMultipleImages() async {
    final ImagePicker picker = ImagePicker();
    final List<XFile> images = await picker.pickMultiImage(
      imageQuality: 80,
      maxWidth: 1200,
    );
    if (images.isEmpty) return;

    setState(() {
      _isUploadingImage = true;
      _uploadProgress = '0/${images.length}';
    });
    int successCount = 0;
    String? failMessage; // 서버가 내려준 실패 사유(예: 저장 용량 초과)
    try {
      for (int i = 0; i < images.length; i++) {
        final image = images[i];
        setState(() => _uploadProgress = '${i + 1}/${images.length}');
        var request = http.MultipartRequest(
          'POST',
          Uri.parse(ApiEndpoints.chatImageUpload),
        );
        final bytes = await image.readAsBytes();
        request.files.add(
          http.MultipartFile.fromBytes('file', bytes, filename: image.name),
        );

        var response = await ApiClient.sendMultipart(request);
        if (response.statusCode == 200) {
          final data = await ApiClient.decodeStreamedBody(response);
          _sendImageMessage(data['imageUrl']);
          successCount++;
        } else {
          debugPrint("❌ 이미지 업로드 실패: ${response.statusCode}");
          if (failMessage == null) {
            try {
              final body =
                  jsonDecode(await response.stream.bytesToString())
                      as Map<String, dynamic>;
              final m = body['message'] as String?;
              if (m != null && m.isNotEmpty) failMessage = m;
            } catch (_) {}
          }
        }
      }
      final fm = failMessage;
      if (fm != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(fm)));
      }
    } catch (e) {
      debugPrint("❌ 이미지 업로드 에러: $e");
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('사진 전송 중 오류가 발생했습니다.')));
      }
    } finally {
      setState(() {
        _isUploadingImage = false;
        _uploadProgress = '';
      });
    }
  }

  // --- [공유 인텐트 처리] ---
  void _handlePendingShare() {
    final share = ShareIntentService().consumePending();
    if (share == null) return;

    if (share.type == 'text' && share.text != null) {
      _controller.text = share.text!;
      _controller.selection = TextSelection.collapsed(
        offset: share.text!.length,
      );
      _focusNode.requestFocus();
    } else if (share.type == 'images' && share.imagePaths != null) {
      _uploadSharedImages(share.imagePaths!);
    }
  }

  Future<void> _uploadSharedImages(List<String> paths) async {
    setState(() => _isUploadingImage = true);
    try {
      for (final path in paths) {
        final bytes = await File(path).readAsBytes();
        final filename = path.split('/').last;

        // 공유 인텐트 직후엔 네트워크가 막 붙는 타이밍이라 일시적으로 끊겨 있을 수 있어
        // 연결 단계 실패(타임아웃/소켓 에러)는 최대 3회까지 재시도한다.
        http.StreamedResponse? response;
        for (int attempt = 1; attempt <= 3; attempt++) {
          var request = http.MultipartRequest(
            'POST',
            Uri.parse(ApiEndpoints.chatImageUpload),
          );
          request.files.add(
            http.MultipartFile.fromBytes('file', bytes, filename: filename),
          );
          try {
            response = await ApiClient.sendMultipart(request);
            break;
          } catch (e) {
            debugPrint("공유 이미지 업로드 재시도 $attempt/3 실패: $e");
            if (attempt == 3) rethrow;
            await Future.delayed(Duration(seconds: attempt));
          }
        }

        if (response!.statusCode == 200) {
          final data = await ApiClient.decodeStreamedBody(response);
          _sendImageMessage(data['imageUrl']);
        } else {
          throw Exception('업로드 실패: ${response.statusCode}');
        }
      }
    } catch (e) {
      debugPrint("공유 이미지 업로드 실패: $e");
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('공유 이미지 전송 실패!')));
      }
    } finally {
      if (mounted) setState(() => _isUploadingImage = false);
    }
  }

  // 클립보드 붙여넣기: 이미지면 전송, 텍스트면 일반 붙여넣기
  Future<void> _handlePaste() async {
    final clipboard = SystemClipboard.instance;
    if (clipboard == null) return;

    final reader = await clipboard.read();

    SimpleFileFormat? imageFormat;
    if (reader.canProvide(Formats.png)) {
      imageFormat = Formats.png;
    } else if (reader.canProvide(Formats.jpeg)) {
      imageFormat = Formats.jpeg;
    }

    if (imageFormat != null) {
      reader.getFile(
        imageFormat,
        (file) async {
          final bytes = await file.readAll();
          final ext = imageFormat == Formats.png ? 'png' : 'jpg';
          await _uploadClipboardImage(bytes, ext);
        },
        onError: (e) {
          debugPrint('클립보드 이미지 읽기 실패: $e');
        },
      );
      return;
    }

    // 이미지 없으면 텍스트 붙여넣기
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (data?.text != null) {
      final sel = _controller.selection;
      final text = _controller.text;
      final newText = text.replaceRange(
        sel.start.clamp(0, text.length),
        sel.end.clamp(0, text.length),
        data!.text!,
      );
      _controller.value = TextEditingValue(
        text: newText,
        selection: TextSelection.collapsed(
          offset: sel.start.clamp(0, text.length) + data.text!.length,
        ),
      );
    }
  }

  Future<void> _uploadClipboardImage(Uint8List bytes, String ext) async {
    setState(() => _isUploadingImage = true);
    try {
      final filename =
          'clipboard_${DateTime.now().millisecondsSinceEpoch}.$ext';
      final request = http.MultipartRequest(
        'POST',
        Uri.parse(ApiEndpoints.chatImageUpload),
      );
      request.files.add(
        http.MultipartFile.fromBytes('file', bytes, filename: filename),
      );
      final response = await ApiClient.sendMultipart(request);
      if (response.statusCode == 200) {
        final data = await ApiClient.decodeStreamedBody(response);
        _sendImageMessage(data['imageUrl']);
      } else {
        throw Exception('업로드 실패: ${response.statusCode}');
      }
    } catch (e) {
      debugPrint('클립보드 이미지 업로드 실패: $e');
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('이미지 전송 중 오류가 발생했습니다.')));
      }
    } finally {
      if (mounted) setState(() => _isUploadingImage = false);
    }
  }

  Future<void> _pickAndUploadImage(ImageSource source) async {
    final ImagePicker picker = ImagePicker();
    final XFile? image = await picker.pickImage(
      source: source,
      imageQuality: 80,
      maxWidth: 1200,
    );
    if (image == null) return;

    setState(() {
      _isUploadingImage = true;
      _uploadProgress = '';
    });
    try {
      var request = http.MultipartRequest(
        'POST',
        Uri.parse(ApiEndpoints.chatImageUpload),
      );
      final bytes = await image.readAsBytes();
      request.files.add(
        http.MultipartFile.fromBytes('file', bytes, filename: image.name),
      );

      var response = await ApiClient.sendMultipart(request);
      if (response.statusCode == 200) {
        final data = await ApiClient.decodeStreamedBody(response);
        _sendImageMessage(data['imageUrl']);
      } else {
        throw Exception('업로드 실패: ${response.statusCode}');
      }
    } catch (e) {
      debugPrint("❌ 이미지 업로드 실패: $e");
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('사진 전송 실패!')));
    } finally {
      setState(() {
        _isUploadingImage = false;
        _uploadProgress = '';
      });
    }
  }

  void _sendImageMessage(String imageUrl) {
    if (stompClient == null) return;

    stompClient!.send(
      destination: '/pub/chat',
      body: jsonEncode({'message': 'IMAGE:$imageUrl', 'writerUid': widget.uid}),
    );
  }

  Future<void> _pickAndUploadFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: [
        'pdf',
        'doc',
        'docx',
        'xls',
        'xlsx',
        'ppt',
        'pptx',
        'txt',
        'csv',
        'zip',
      ],
    );
    if (result == null || result.files.isEmpty) return;
    final picked = result.files.first;
    final bytes = picked.bytes ?? await File(picked.path!).readAsBytes();

    setState(() {
      _isUploadingImage = true;
      _uploadProgress = '';
    });
    try {
      var request = http.MultipartRequest(
        'POST',
        Uri.parse(ApiEndpoints.chatFileUpload),
      );
      request.files.add(
        http.MultipartFile.fromBytes('file', bytes, filename: picked.name),
      );
      var response = await ApiClient.sendMultipart(request);
      if (response.statusCode == 200) {
        final data = await ApiClient.decodeStreamedBody(response);
        _sendFileMessage(data['fileUrl'], data['originalName']);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('파일 전송 실패!')));
      }
    } finally {
      setState(() {
        _isUploadingImage = false;
        _uploadProgress = '';
      });
    }
  }

  void _sendFileMessage(String fileUrl, String fileName) {
    stompClient?.send(
      destination: '/pub/chat',
      body: jsonEncode({
        'message': 'FILE:$fileUrl|||$fileName',
        'writerUid': widget.uid,
      }),
    );
  }

  // --- 메시지 롱프레스 옵션 ---
  void _showMessageOptions(dynamic chat) {
    final isMe = chat['writerUid'] == widget.uid;
    final msg = (chat['message'] as String?) ?? '';
    final isImage = msg.startsWith('IMAGE:');
    final isFile = msg.startsWith('FILE:');
    showModalBottomSheet(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.reply),
              title: const Text("답장"),
              onTap: () {
                Navigator.pop(context);
                _setReplyTarget(chat);
              },
            ),
            if (!isImage && !isFile)
              ListTile(
                leading: const Icon(Icons.copy),
                title: const Text("복사"),
                onTap: () {
                  Navigator.pop(context);
                  Clipboard.setData(ClipboardData(text: msg));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('복사됐어'),
                      duration: Duration(seconds: 1),
                    ),
                  );
                },
              ),
            if (isMe && !isImage && !isFile && chat['id'] != null)
              ListTile(
                leading: const Icon(Icons.edit),
                title: const Text("수정"),
                onTap: () {
                  Navigator.pop(context);
                  _showEditDialog(chat);
                },
              ),
            if (isMe && chat['id'] != null)
              ListTile(
                leading: const Icon(Icons.delete, color: Colors.red),
                title: const Text("삭제"),
                onTap: () {
                  Navigator.pop(context);
                  _showDeleteDialog(chat);
                },
              ),
          ],
        ),
      ),
    );
  }

  // --- 메시지 수정 ---
  void _showEditDialog(dynamic chat) {
    final original = (chat['message'] as String? ?? '').trim();
    final controller = TextEditingController(text: original);
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text("메시지 수정"),
        content: AppTextField(
          controller: controller,
          maxLines: null,
          autofocus: true,
          hint: "메시지를 입력하세요",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text("취소"),
          ),
          TextButton(
            onPressed: () {
              final newText = controller.text.trim();
              if (newText.isNotEmpty && newText != original) {
                Navigator.pop(context);
                _editMessage(chat['id'] as int, newText);
              } else {
                Navigator.pop(context);
              }
            },
            child: const Text("완료"),
          ),
        ],
      ),
    ).then((_) => controller.dispose());
  }

  Future<void> _editMessage(int id, String newText) async {
    final idx = _chats.indexWhere((c) => (c['id'] as num?)?.toInt() == id);
    if (idx == -1) return;
    final originalMessage =
        (_chats[idx] as Map<String, dynamic>)['message'] as String?;
    _pendingEditIds.add(id);
    setState(() {
      (_chats[idx] as Map<String, dynamic>)['message'] = newText;
    });
    try {
      final response = await ApiClient.patch(
        Uri.parse(ApiEndpoints.chatById(id)),
        body: jsonEncode({'message': newText}),
      );
      if (response.statusCode != 200) {
        _pendingEditIds.remove(id);
        setState(() {
          (_chats[idx] as Map<String, dynamic>)['message'] = originalMessage;
        });
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('메시지 수정에 실패했어'),
              duration: Duration(seconds: 2),
            ),
          );
        }
      }
    } catch (e) {
      _pendingEditIds.remove(id);
      setState(() {
        (_chats[idx] as Map<String, dynamic>)['message'] = originalMessage;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('메시지 수정에 실패했어'),
            duration: Duration(seconds: 2),
          ),
        );
      }
    }
  }

  // --- 메시지 삭제 ---
  void _showDeleteDialog(dynamic chat) {
    // 자기 메시지만 삭제 가능
    if (chat['writerUid'] != widget.uid) return;
    if (chat['id'] == null) return;

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text("메시지 삭제"),
        content: const Text("이 메시지를 삭제할까요?"),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text("취소"),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              _deleteChat(chat['id']);
            },
            child: const Text("삭제", style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
  }

  Future<void> _deleteChat(dynamic chatId) async {
    // 즉시 로컬 상태 업데이트 (optimistic update)
    setState(() {
      _chats.removeWhere((c) => c['id'] == chatId);
    });
    try {
      final response = await ApiClient.delete(
        Uri.parse(ApiEndpoints.chatById(chatId as int)),
      );
      if (response.statusCode != 200) {
        debugPrint("메시지 삭제 실패: ${response.statusCode}");
      }
    } catch (e) {
      debugPrint("메시지 삭제 에러: $e");
    }
  }

  // 답장 대상 설정
  void _setReplyTarget(dynamic chat) {
    setState(() {
      _replyTarget = chat;
    });
    _focusNode.requestFocus();
  }

  // 답장 취소
  void _cancelReply() {
    setState(() {
      _replyTarget = null;
    });
  }

  // --- 채팅 검색 메뉴 ---
  void _openWordSearch() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ChatSearchListPage(uid: widget.uid)),
    ).then((result) {
      if (result != null && result is int) {
        _loadAndScrollToMessage(result);
      }
    });
  }

  // 검색 결과 클릭 시 해당 메시지 로드 후 스크롤
  Future<void> _loadAndScrollToMessage(int targetId) async {
    try {
      // 이전 메시지(타겟 포함)와 이후 메시지를 동시에 로드
      final responses = await Future.wait([
        ApiClient.get(Uri.parse('$httpUrl?before=${targetId + 1}&size=50')),
        ApiClient.get(Uri.parse('$httpUrl?after=$targetId&size=50')),
      ]);

      if (responses[0].statusCode == 200) {
        final older = ApiClient.decodeBody(responses[0]) as List;
        final newer = responses[1].statusCode == 200
            ? ApiClient.decodeBody(responses[1]) as List
            : <dynamic>[];

        // 닉네임 일괄 조회
        final allChats = [...older, ...newer];
        final partnerUids = allChats
            .map((c) => c['writerUid']?.toString() ?? '')
            .where(
              (uid) =>
                  uid.isNotEmpty &&
                  uid != widget.uid &&
                  !_nicknameCache.containsKey(uid),
            )
            .toSet();
        if (partnerUids.isNotEmpty) {
          await Future.wait(partnerUids.map((uid) => _getNickname(uid)));
        }

        setState(() {
          _chats = [...older, ...newer];
          _hasMore = older.length >= 50;
          _hasNewer = newer.length >= 50;
          _highlightedMessageId = targetId;
          _isJumpingToMessage = true;
        });

        _scrollToTargetMessage(newerCount: newer.length);

        Future.delayed(_targetFocusDuration, () {
          if (mounted) setState(() => _highlightedMessageId = null);
        });
      }
    } catch (e) {
      debugPrint('메시지 이동 실패: $e');
      _isJumpingToMessage = false;
    }
  }

  // 타겟 메시지를 화면 중앙에 위치시킨다.
  //
  // 한 번 스크롤하고 끝내면 안 되는 이유가 두 가지다.
  //  1) ListView.builder는 아직 빌드되지 않은 아이템의 높이를 평균값으로 추정한다.
  //     채팅 버블은 높이가 제각각(사진 200px / 텍스트 한 줄 / 답장 인용)이라 인덱스
  //     비율로 계산한 오프셋은 실제 위치와 화면 몇 개 분량까지 어긋날 수 있다.
  //  2) 링크가 포함된 메시지의 미리보기(AnyLinkPreview)는 로딩이 끝난 뒤에야 높이가
  //     확정된다(자리표시자 60px → 실제 카드 높이, 실패 시 0). 타겟보다 아래쪽
  //     (= 더 최신) 메시지에서 이 일이 일어나면 스크롤 오프셋은 그대로인데 타겟만
  //     화면 밖으로 밀려난다. 스크롤 직후엔 맞았다가 잠시 뒤 엉뚱한 메시지가 보이는
  //     증상의 원인.
  //
  // 그래서 (a) 타겟의 실제 RenderBox 위치를 읽어 보정하고, (b) 하이라이트가 유지되는
  // 동안 짧게 반복 보정해 늦게 확정되는 높이까지 흡수한다. 사용자가 직접 스크롤을
  // 시작하면 즉시 손을 뗀다.
  void _scrollToTargetMessage({required int newerCount}) {
    _targetCenterTimer?.cancel();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) {
        _isJumpingToMessage = false;
        return;
      }

      // reverse: true 리스트에서는 ListView index 0 = 최신(맨 아래, offset 0)이고
      // index가 커질수록 오래된 메시지 = offset이 커진다.
      // 타겟은 older의 마지막이므로 ListView index = newerCount → 비율도 newerCount / N.
      // (여기서는 타겟이 빌드되게 만드는 게 목적이고, 정확한 위치는 아래에서 보정한다)
      final position = _scrollController.position;
      final ratio = _chats.isEmpty ? 0.5 : newerCount / _chats.length;
      _scrollController.jumpTo(
        (position.maxScrollExtent * ratio).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );

      // 위 jumpTo가 레이아웃에 반영된 다음 프레임에 1차 보정.
      // (같은 프레임에서 바로 재면 position.pixels만 새 값이고 렌더 위치는 아직 옛날
      //  것이라 엉뚱한 오프셋이 나온다)
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _centerOnTargetMessage(),
      );

      final deadline = DateTime.now().add(_targetFocusDuration);
      _targetCenterTimer = Timer.periodic(const Duration(milliseconds: 80), (
        timer,
      ) {
        if (!mounted ||
            !_scrollController.hasClients ||
            DateTime.now().isAfter(deadline) ||
            // 사용자가 직접 스크롤을 시작했으면 더 이상 끼어들지 않는다
            _scrollController.position.userScrollDirection !=
                ScrollDirection.idle) {
          timer.cancel();
          _targetCenterTimer = null;
          _isJumpingToMessage = false;
          return;
        }
        _centerOnTargetMessage();
      });
    });
  }

  // 타겟의 실제 렌더 위치를 읽어 화면 중앙으로 보정 (이미 중앙이면 아무것도 하지 않음)
  void _centerOnTargetMessage() {
    final renderObject = _targetMessageKey.currentContext?.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.attached) return; // 아직 빌드 전
    final viewport = RenderAbstractViewport.maybeOf(renderObject);
    if (viewport == null) return;

    final position = _scrollController.position;
    final revealed = viewport
        .getOffsetToReveal(renderObject, 0.5)
        .offset
        .clamp(position.minScrollExtent, position.maxScrollExtent);

    if ((revealed - position.pixels).abs() < 1.0) return; // 이미 제자리
    _scrollController.jumpTo(revealed);
  }

  void _openCalendarSearch() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ChatCalendarPage(uid: widget.uid)),
    );
  }

  // 스크롤 맨 아래로 내리는 함수
  // (reverse: true 이므로 pixels == 0 이 맨 아래 = 최신 메시지)
  void _scrollToBottom() {
    // 검색 결과 위치 보정과 맨 아래 이동이 서로 스크롤을 뺏지 않도록 보정을 먼저 중단
    _targetCenterTimer?.cancel();
    _targetCenterTimer = null;
    _isJumpingToMessage = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
    });
  }

  // --- AI 채팅 검색 ---
  void _showAiSearch() {
    final TextEditingController queryController = TextEditingController();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 20,
          bottom: MediaQuery.of(context).viewInsets.bottom + 20,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.auto_awesome, size: 20),
                SizedBox(width: 8),
                Text(
                  'AI 채팅 검색',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ],
            ),
            const SizedBox(height: 12),
            AppTextField(
              controller: queryController,
              autofocus: true,
              hint: '예) 최근에 놀러가고 싶다고 했던 곳들',
              onSubmitted: (_) {
                if (queryController.text.isNotEmpty) {
                  Navigator.pop(context);
                  _callAiSearch(queryController.text);
                }
              },
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.primary,
                  foregroundColor: Theme.of(context).colorScheme.onPrimary,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                onPressed: () {
                  if (queryController.text.isNotEmpty) {
                    Navigator.pop(context);
                    _callAiSearch(queryController.text);
                  }
                },
                child: const Text('검색'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _callAiSearch(String query) async {
    // 로딩 다이얼로그
    unawaited(
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => AlertDialog(
          content: Row(
            children: [
              CircularProgressIndicator(
                color: Theme.of(context).colorScheme.primary,
              ),
              SizedBox(width: 16),
              Text('AI가 채팅을 분석 중...'),
            ],
          ),
        ),
      ),
    );

    String? result;
    try {
      final response = await ApiClient.get(
        Uri.parse(ApiEndpoints.aiSearchQuery(query)),
      );
      if (response.statusCode == 200) {
        result = ApiClient.decodeBody(response) as String;
      }
    } catch (e) {
      // result는 null 유지
    }

    if (!mounted) return;
    Navigator.pop(context); // 로딩 닫기 (항상 정확히 한 번만)

    if (result != null) {
      _showAiResult(query, result);
    } else {
      _showAiError();
    }
  }

  void _showAiResult(String query, String result) {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Row(
          children: [
            Icon(
              Icons.auto_awesome,
              color: Theme.of(context).colorScheme.onSurface,
              size: 18,
            ),
            const SizedBox(width: 8),
            const Text('AI 검색 결과', style: TextStyle(fontSize: 16)),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  query,
                  style: TextStyle(
                    fontSize: 13,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              MarkdownBody(
                data: result,
                styleSheet: MarkdownStyleSheet.fromTheme(
                  Theme.of(context),
                ).copyWith(p: const TextStyle(fontSize: 14, height: 1.5)),
              ),
            ],
          ),
        ),
        actions: [
          IconButton(
            tooltip: '복사',
            icon: const Icon(Icons.copy, size: 20),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: result));
              Navigator.pop(context);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('결과가 클립보드에 복사되었습니다.')),
              );
            },
          ),
          IconButton(
            tooltip: '채팅으로 전송',
            icon: const Icon(Icons.send, size: 20),
            onPressed: () {
              Navigator.pop(context);
              _controller.text = result;
              _controller.selection = TextSelection.collapsed(
                offset: result.length,
              );
              _focusNode.requestFocus();
            },
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('닫기'),
          ),
        ],
      ),
    );
  }

  void _showAiError() {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('AI 검색에 실패했습니다. 잠시 후 다시 시도해주세요.')),
    );
  }

  bool _isSameDate(String? date1, String? date2) =>
      DateFormatter.isSameDate(date1, date2);

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_showChatSearchMenu,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (_showChatSearchMenu) setState(() => _showChatSearchMenu = false);
      },
      child: Column(
        children: [
          // 채팅 검색 메뉴 툴바
          if (_showChatSearchMenu)
            ChatSearchToolbar(
              onSearch: _openWordSearch,
              onCalendar: _openCalendarSearch,
              onAiSearch: _showAiSearch,
              onMediaGallery: () {
                setState(() => _showChatSearchMenu = false);
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const ChatMediaPage()),
                );
              },
              onClose: () => setState(() => _showChatSearchMenu = false),
            ),

          // 채팅 리스트 영역
          Expanded(
            child: Stack(
              children: [
                GestureDetector(
                  onLongPress: () => setState(() => _showChatSearchMenu = true),
                  child: ListView.builder(
                    controller: _scrollController,
                    reverse: true,
                    // 검색 결과 등에서 특정 메시지로 점프할 때는 인덱스 기반 위치 추정이
                    // 부정확할 수 있어(버블 높이가 제각각) cacheExtent를 크게 잡아
                    // 로드된 메시지 전체가 빌드되도록 해서 ensureVisible이 항상 타겟을 찾도록 한다.
                    cacheExtent: _highlightedMessageId != null ? 20000 : null,
                    padding: const EdgeInsets.fromLTRB(8, 16, 8, 4),
                    itemCount: _chats.length + (_isLoadingMore ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (_isLoadingMore && index == _chats.length) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Center(
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        );
                      }
                      final chatIndex = _chats.length - 1 - index;
                      final chat = _chats[chatIndex];
                      final String? createdAt =
                          chat['created_at'] ?? chat['createdAt'];

                      bool showDateDivider = false;
                      if (chatIndex == 0) {
                        showDateDivider = true;
                      } else {
                        final prevChat = _chats[chatIndex - 1];
                        final prevDate =
                            prevChat['created_at'] ?? prevChat['createdAt'];
                        showDateDivider = !_isSameDate(createdAt, prevDate);
                      }

                      final isTarget =
                          _highlightedMessageId != null &&
                          chat['id'] == _highlightedMessageId;

                      return ChatBubble(
                        key: ValueKey('chat_${chat['id'] ?? index}'),
                        chat: Map<String, dynamic>.from(chat),
                        myUid: widget.uid,
                        showDateDivider: showDateDivider,
                        isHighlighted: isTarget,
                        targetKey: isTarget ? _targetMessageKey : null,
                        nicknameCache: _nicknameCache,
                        profileImageCache: _profileImageCache,
                        allChats: _chats,
                        onReply: _setReplyTarget,
                        onLongPress: _showMessageOptions,
                        onScrollToReply: _loadAndScrollToMessage,
                        onRetry: chat['_status'] == 'failed'
                            ? () => _retryFailedMessage(chat)
                            : null,
                        couponImageUrls: _couponImageUrls,
                      );
                    },
                  ),
                ),

                // 맨 아래로 스크롤 버튼 (과거 메시지 보다가 최신으로 돌아가기)
                Positioned(
                  right: 12,
                  bottom: 12,
                  child: AnimatedOpacity(
                    opacity: _showScrollToBottomButton ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 200),
                    child: IgnorePointer(
                      ignoring: !_showScrollToBottomButton,
                      child: GestureDetector(
                        onTap: _scrollToBottom,
                        child: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Theme.of(context).colorScheme.surface,
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.12),
                                blurRadius: 6,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                          child: Icon(
                            Icons.keyboard_arrow_down,
                            color: Theme.of(context).colorScheme.onSurface,
                            size: 24,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),

          // 상대방 입력 중 표시
          ChatTypingIndicator(typingNotifier: _partnerTypingNotifier),

          // 사진 업로드 중 표시
          if (_isUploadingImage)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    _uploadProgress.isEmpty
                        ? "전송 중..."
                        : "전송 중... ($_uploadProgress)",
                    style: TextStyle(
                      fontSize: 13,
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                ],
              ),
            ),

          // 답장 미리보기 바
          if (_replyTarget != null)
            ChatReplyPreview(
              replyTarget: Map<String, dynamic>.from(_replyTarget!),
              myUid: widget.uid,
              nicknameCache: _nicknameCache,
              onCancel: _cancelReply,
            ),

          // 입력창
          ChatInputBar(
            controller: _controller,
            focusNode: _focusNode,
            onTypingChanged: _onTypingChanged,
            onSend: _sendMessage,
            onAttachment: _showAttachmentSheet,
            sendScaleAnim: _sendScaleAnim,
            sendAnimController: _sendAnimController,
            onPaste: supportsClipboardPaste ? _handlePaste : null,
          ),
        ],
      ),
    );
  }
}
