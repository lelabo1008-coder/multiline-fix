//
//  Vanish.m  —  VanishTalk (카카오톡 전용 자체 패치)  final-fast (final 동작 그대로 + 시작 경로 최적화)
//
//  카카오톡(iOS) 안에서만 동작하는 dylib 소스. 라인(jp.naver.line) 패치는
//  같은 저장소의 MultiLineFix.m 이 그대로 담당하며, 이 파일은 서로 건드리지 않는다.
//
//  1) 광고 숨김  : AdFitPM 프레임워크의 광고 로더 호출 + 카카오톡 쪽 수신 콜백을
//                  런타임에서 무력화한다(네트워크 요청도 나가지 않는다).
//                  · v3: BizBoardProvider -loadWithUserObject:contentBlock 훅 제거
//                        ('지금 → 카톡이벤트' 탭이 빈 화면이 되던 원인)
//                        ThreadAdLoader 맹글 이름 오타 수정(17자 → 14자)
//                        비즈보드 셀(채팅 목록 상단 자리) 접기
//                  · v4: BrandChip 훅 2개 제외('지금 → 카톡이벤트' 페이지 로딩 오류),
//                        더보기 탭 중간 광고 컨테이너(LocalBizboardUIView/NativeADUIView)
//                        · BizBoardTemplate 접기(중간 공백), 시작 시 무거운 훅/로그는
//                        메인큐로 미뤄 스플래시 지연 완화
//  2) 삭제된 메시지 보기 : GRDB.framework(및 앱 본문)의 sqlite3_* GOT 엔트리를
//                  Mach-O 심볼 포인터 리바인딩(fishhook 방식 자체 구현)으로 바꿔,
//                  삭제 비트(0x4000) 필터를 SQL 단계에서 무력화하고 type 컬럼을
//                  원래 메시지 타입으로 투영(projection)한다.
//                  · 근거: reports/vanish_26.11.0_v2_root_cause.md
//                  · v4: type IN/=/NOT IN 비교식에도 마스크(SQL 읽기 투영),
//                        삭제된 순수 텍스트 메시지 'message' 컬럼 앞에 "[삭제됨] " 표시
//                        (sqlite3_column_text/bytes 리바인딩, 기본 ON · vanish.deleted.badge)
//                  · v5: 일반채팅(Message 테이블)은 본문이 암호문이라 SQL 접두사가 안 먹는다
//                        → 삭제된 일반채팅 텍스트 행의 원본 암호문을 기억해 두고
//                          KAODatabaseCrypto +decryptWithIdentifier:source: 결과(복호문) 앞에
//                          "[삭제됨] " 를 붙인다(오픈채팅 OpenChatMessage 는 평문이라 기존 그대로).
//                  · v6: 사진·동영상(미디어) 말풍선 [삭제됨] 배지 — 삭제된 미디어 행의
//                        (chatId, serverLogId) 를 SQL 읽기 시점에 레지스트리에 기록하고,
//                        ChattingTableViewController -tableView:willDisplayCell:forRowAtIndexPath:
//                        에서 셀의 MediaMessageCellView → ChatMessage.record 로 (chatID, serverLogID)를
//                        읽어 레지스트리에 있으면 말풍선 우상단에 라벨(tag 919191)을 표시한다.
//                        (v3~v5 의 공백 접기 추측 훅들은 실효가 없어 모두 제거함)
//                  · v7: 미디어 배지 가드 수정 — message 객체의 leaf 클래스는 PhotoMessage/MovieMessage
//                        처럼 ChatMessage 의 서브클래스라 이름에 "ChatMessage" 가 없다 → 상속 체인 확인.
//                        + 오픈채팅 탭(OpenChatsTableViewController) 위·아래 광고 행 공백 제거 —
//                        willDisplayCell 에서 광고 셀(FeedAD/BizBoard/AdFit)을 판별해 indexPath 를 set 에
//                        기록하고, heightForRow / estimatedHeightForRow 가 그 행에 0.0 을 반환(헤더 6.0 도 0).
//                        일반 채팅방 행은 set 에 없으면 원본 호출 그대로.
//                  · v8: (v7 실행 즉시 강제종료 원인 수정) 오픈채팅 테이블은 UITableViewDiffableDataSource
//                        기반이라 v7 이 willDisplayCell 직후 dispatch_async 로 부르던
//                        reloadRowsAtIndexPaths:withRowAnimation: 이 스냅샷 적용/행 수 변경과 겹치면
//                        NSInternalInconsistencyException 으로 앱이 즉시 종료된다 → reloadRows 호출을
//                        완전히 제거하고, 행 삽입·삭제 없이 높이만 다시 계산하는
//                        beginUpdates/endUpdates(1회 합침, window 표시 중일 때만, @try/@catch 격리)로 교체.
//                  · v9: 26.11.1 새 제네릭 셀 ChatBubbleCell 에서 MediaMessageCellView 서브뷰가 없어
//                        v8 미디어 배지가 안 뜨던 문제 → VNCellBubbleMessage(ChatBubbleCell.coordinator →
//                        chatSubmenuHandler → message) 경로 추가, VNMediaRecordFromMessage 로 분리,
//                        부착 대상은 mv → chatContentView → contentView 우상단. 미디어 행 레지스트리
//                        (vn_media_contains)에 있을 때만 표시하고 아니면 hidden=YES.
//                        오픈채팅 하단 회색 스켈레톤(OpenChatsFeedADTableViewCell) 행 높이 0:
//                        heightForRow/estimatedHeightForRow 에 보이는 셀 직접 판별 폴백 +
//                        광고 셀 -didMoveToWindow 스위즐(indexPath 등록) + didEndDisplayingCell 정리 +
//                        갱신 상한 32 → 256.
//                  · v10: v9 실행 즉시 강제종료 원인 수정 — VNOCRowShouldCollapse 가 높이 질의 중에
//                        [tableView cellForRowAtIndexPath:] 를 불러 UIKit 이 행 데이터를 만들며
//                        heightForRowAtIndexPath: 를 다시 호출 → 무한 재귀(스택 오버플로우)로
//                        부팅 직후 흰 화면 상태에서 죽었다. 테이블 조회를 제거하고 set 조회만 하며,
//                        높이 훅에 재진입 가드를 둔다. VNAddOverride 의 fallback 은
//                        method_setImplementation → class_replaceMethod 로 바꿔 상위 클래스 전역
//                        교체 위험을 없앴다.
//                  · v11: 실기기 런타임 진단 로그 수집판(동작 변경 없음, 읽기 전용 로깅만 추가)
//                        — 인메모리 링 버퍼 VNDiagLog(최대 120줄, 타임스탬프 없음). 기존 [Vanish] 로그는
//                          VNLog 헬퍼로 NSLog + VNDiagAdd 에 함께 기록.
//                        — 흔들기 메뉴(정보 섹션)에 [진단 로그 복사] 행 추가: VNDiagCopyText() 로
//                          전체 로그를 UIPasteboard 에 복사 후 "복사 완료 (N줄)" 알림.
//                        — ① 채팅방 미디어 배지(VNMediaBadgeUpdate): 첫 10셀의 cell/mv/coord/handler/msg/
//                          recOK(why,chat,log,kind)/vn_media_contains/contentView 서브뷰 1~2단계 요약.
//                          coordinator 가 nil 이면 셀 ivar 이름 목록만 1회 기록(포인터 역참조 없음).
//                        — ② 오픈채팅 willDisplayCell: 첫 20셀의 section-row/클래스/높이/hidden/서브뷰 1단계
//                          (FeedAD·Skeleton·BizBoard·AdFit 플래그) + OpenChatsFeedADTableViewCell
//                          -didMoveToWindow 호출 여부와 tv/ip 값.
//                        — ③ ChatListViewController -collectionView:willDisplayCell:forItemAtIndexPath:
//                          자기 method list 의 v40 타입만 VNAddOverride 로 스위즐(원본 먼저 호출).
//                          section<=2 · item<5 · 첫 20회만 sec-item/클래스/높이/서브뷰 1단계 기록, 셀을
//                          바꾸지 않는 읽기 전용.
//                        — 설정 화면 버전 표기 "Vanish 1.1-diag".
//                  · v12: v11 실기기 진단 로그로 확정한 3가지 수정 (진단 링버퍼·[진단 로그 복사] 유지)
//                        — ① 채팅방 미디어 [삭제됨] 배지: v11은 mv(PhotoMessageCellView)에 붙였는데
//                          willDisplayCell 시점 mv bounds 가 0 이고 다른 서브뷰에 가려 안 보였다.
//                          → cell.contentView 에 직접 부착 + Auto Layout(top=anchor.top+6,
//                            trailing=anchor.trailing-8) + zPosition 999 + bringSubviewToFront.
//                            재사용 시 기존 tag 919191 라벨 제거 후 새 anchor 로 재생성(제약 충돌 없음).
//                            배경 빨강(반투명)·흰 글씨·bold 11pt·cornerRadius 6·clipsToBounds.
//                        — ② 오픈채팅 광고 행 공백: VNOCIsAdClassName 을 대소문자 무시
//                          (localizedCaseInsensitiveContainsString:)로 바꾸고 "ChatsListAdCell"
//                          (26.11.1 오픈채팅 1-2 h=66.0 의 정체) 를 추가. "BizboardCollectionCell" 도 포함.
//                        — ③ 일반채팅 상단 공백: 바이너리 `canDisplayBizboard` 소비 지점 패치
//                          (0x100a67b04 csel → mov x0,xzr, work_kt2611/patch_26111_v12.json) 와 함께,
//                          VNHideAds 클래스명 기반(대소문자 무시) 광고 셀 숨김 훅을 추가
//                          (TalkAppBase.BizboardCollectionCell / KakaoTalk.ChatsListAdCell / ChatListADCollectionCell).
//                        — 설정 화면 버전 표기 "Vanish 1.2".
//                  · v13: 사진·동영상 [삭제됨] 배지가 화면에 안 보이던 문제 수정 —
//                        Auto Layout(제약) 대신 frame 기반(translatesAutoresizingMaskIntoConstraints=YES)
//                        으로 cell.contentView 에 붙이고, willDisplayCell 에서 즉시 1회 + dispatch_async
//                        메인큐 다음 틱(레이아웃 패스 후)에 한 번 더 좌표를 잡는다(셀 associated object 로
//                        현재 logID 저장 → 재사용 시 다른 메시지면 무시).
//                        targetRect: mv(MediaMessageCellView) bounds>20 → contentView 서브트리(depth≤5)의
//                        가장 큰 UIImageView/Photo·Movie·MediaMessageCellView → Received/SentBubbleCell 폴백.
//                        배지 54×20, x=maxX(target)-60, y=minY(target)+6 (클램프: x≥4, y≥2, x+bw≤width-4),
//                        zPosition 9999 + bringSubviewToFront. 진단 로그 "[diag][badge] placed ..." 최대 6회.
//                        — 설정 화면 버전 표기 "Vanish 1.3".
//                  · v14: 미디어 [삭제됨] 배지를 사진 안쪽 우상단 → "시간 바로 위" 3pt 로 이동.
//                        container 서브트리에서 ChatBubble.BubbleStatusStackView(width>10, height>8, hidden==NO)를
//                        찾아 statusRect 계산 → bw=50, bh=18, y=statusRect.y - bh - 3.
//                        받은(ReceivedBubbleCell): x=statusRect.x / 보낸(SentBubbleCell): x=statusRect.maxX-bw.
//                        statusRect 없으면 폴백: 받은 x=target.maxX+6, 보낸 x=target.x-bw-6, y=target.maxY-38.
//                        클램프 x≥4, x+bw≤width-4, y≥2, y+bh≤height-2.
//                        진단 로그 "[diag][badge] placed frame=… statusRect=… targetRect=… sent=%d" 최대 6회.
//                        + WRITE SQL 진단: prepare 성공 후 zSql 이 UPDATE+message 또는 INSERT+deleted 이면
//                        "[Vanish][SQL] WRITE seen: …" (최대 30회, vnUpdLogs), bind_int64/bind_text 값은
//                        "[Vanish][SQL] WRITE bind #i = v …" (최대 60회, vnUpdBindLogs).
//                        — 설정 화면 버전 표기 "Vanish 1.4".
//                  · v15: v14 실기기 로그에서 UPDATE "ChatUnreadInfo" 가 진단 로그를 소진해
//                        UPDATE "Message" bind 값이 안 찍히던 문제 수정 +
//                        UPDATE "Message"/"OpenChatMessage" 의 type 0x4000(삭제 비트) 감지 시 즉시
//                        미디어 등록 + 화면 갱신.
//                        — WRITE 로그 필터를 UPDATE "Message"/UPDATE "OpenChatMessage"/
//                          INSERT INTO "DeletedMessage" 만으로 축소(ChatUnreadInfo 제외).
//                          UPDATE Message/OpenChatMessage 의 "WRITE seen:" 는 %.600s, bind/text 는 최대 120회.
//                        — prepare 성공 후 SQL 이 UPDATE "Message"/"OpenChatMessage" 이고 SET 에 type 이 있으면
//                          SET/WHERE 의 ? 파라미터 번호를 파싱해 64칸 슬롯 링에 저장
//                          (typeIdx/chatIdx/logIdx/idIdx/kind). bind_int64 시
//                          idx==typeIdx && (v & 0x4000) && (v & 0x3fff)!=1 → hit,
//                          chat/log/rowId 수집 후 log!=0 이면 vn_media_add + "UPDATE deleted media registered" 로그.
//                          log==0 && rowId!=0 이면 같은 db 핸들(sqlite3_db_handle)의 원본 L->prepare_v2 를
//                          thread-local 재진입 가드로 우회해 SELECT chatId, serverLogId FROM Message WHERE ID=? 조회.
//                          등록 후 메인큐에서 보이는 채팅방 BubbleCell 들의 VNMediaBadgeUpdate 를 다음 프레임에 재실행.
//                        — 설정 화면 버전 표기 "Vanish 1.5".
//                  · v16: v15 실기기 로그에서 UPDATE "Message" 훅은 걸렸으나 SendingMessage 의
//                        INSERT/UPDATE 가 vnUpdBindLogs 120회를 전부 소진해 UPDATE "Message" bind 값이 잘림.
//                        — vn_sql_write_diag_kind(): 첫 키워드(INSERT/UPDATE) + [OR …] + [INTO] + [schema.]테이블을
//                          정확히 파싱해 UPDATE "Message"/UPDATE "OpenChatMessage"/INSERT "DeletedMessage"
//                          (따옴표·대소문자 무관)만 허용. SendingMessage·ChatUnreadInfo·INSERT "Message" 전면 제외.
//                        — WRITE bind/text 최대 200회(vnUpdBindLogs), SQL 미리보기는 짧은 라벨(예: "UPDATE Message").
//                          WRITE seen 은 %.600s 유지, 진단 링버퍼 VN_DIAG_MAX 120 → 240.
//                        — vn_bind_impl / vn_bind_text_impl 에서 UPDATE "Message" 의 status#3·supplement#5·
//                          type2#7·extraInfo#12(+ serverLogId#14·type#15·chatId#21·id#32) 값을
//                          "UPDATE Message field <name>(#i) = …" 로 라벨을 붙여 기록(최대 120회, vnUpdFieldLogs).
//                        — 설정 화면 버전 표기 "Vanish 1.6".
//                  · v17: 삭제 방지 5곳 패치가 DB 덮어쓰기를 막아 UPDATE "Message" 의 type 0x4000 이 더 이상
//                        기록되지 않으므로, 런타임 삭제 신호를 직접 잡아 별도 저장소에 영구 보관한다.
//                        — (A) `vanish.deleted.ids.v1` (NSUserDefaults, "chatId:logId" 문자열, 최근 2,000건 FIFO):
//                          시작 시 vn_deleted_store_load() 가 메모리 미디어 링(vn_media_add, kind 0·1)으로 전부 로드.
//                          vn_persist_deleted_id(chat, log) → 링 등록 + NSUserDefaults 추가(비동기) + 배지 즉시 갱신
//                          (메인큐 즉시 + 0.15초 뒤 1회, vn_trigger_badge_refresh).
//                        — (B) 실시간 삭제 감지 훅 3종(VNHookDeletion):
//                          ① -[NSNotificationCenter postNotificationName:object:userInfo:] 스위즐 —
//                             이름(대소문자 무시)에 delete/rewrite/blind 가 있으면 `[Vanish][notif] name=… keys=…`
//                             (최대 40회) 로그 + userInfo 의 logId(또는 logID·serverLogId)≠0 이면 chatId 와 함께 영구 저장.
//                             이름에 sync/loco 가 있고 userInfo 에 logId 가 있으면 `[Vanish][notif-loco]` (최대 20회)만 기록.
//                          ② didDeletedMessage: (ChattingTableViewController) · onNotifyLocoSyncDelete: ·
//                             onNotifyChatMessageDeleted: (BaseChattingViewController/BaseThreadViewController) —
//                             NSNotification.userInfo 의 chatId/logId 로 저장 + `[Vanish][hook] … chat=… log=…`.
//                          ③ deleteMenuAction: (ChatMessageCellViewSubmenuHandler) — 보조 진단 로그만
//                             (`[Vanish][hook] deleteMenuAction chat=… log=…`), 저장은 하지 않음.
//                        — (C) v14~v16 의 WRITE seen/bind/text/field 진단 로그는 모두 끄고(UPDATE type 0x4000
//                          감지 훅·UPDATE deleted media 등록 등 기능은 유지), 로그는 notif·hook·badge 위주로 정리.
//                        — 배지 위치는 v14~v16 의 "시간(BubbleStatusStackView) 바로 위" 그대로.
//                        — 설정 화면 버전 표기 "Vanish 1.7".
//                  · v18: v17 알림 훅 보강 — 이름 필터 없이 logId 키 기반으로 삭제 알림을 포착.
//                        — NSNotificationCenter 스위즐 3종: postNotificationName:object:userInfo: +
//                          postNotificationName:object: + postNotification:(NSNotification *) — 같은
//                          스레드에서 내부가 다른 훅 메서드를 다시 불러도(같은 알림 이름) 중복 기록하지 않는다.
//                        — userInfo 에 logId/logID/serverLogId/messageLogId(대소문자 무시 "logid" 포함) 키가
//                          있으면 알림 이름과 무관하게 `[Vanish][notif-logid] name=… keys=… userInfo=…` (최대 40회).
//                        — 이름에 msg/chat/del/sync/loco/rewr/blind 가 있고 userInfo 가 있으면
//                          `[Vanish][notif-chat] name=… keys=…` (최대 30회, UIKeyboard 등 시스템 알림 제외).
//                        — delete/rewrite/blind 이름 + logId 는 기존대로 vn_persist_deleted_id + 배지 갱신 유지.
//                        — _TtC9KakaoTalk38ChatMessageCellViewMimicSubmenuHandler -deleteAllActionBlock /
//                          -setDeleteAllActionBlock: 스위즐 → `[Vanish][hook] mimic deleteAllActionBlock` (최대 30회).
//                        — UIAlertAction +actionWithTitle:style:handler: 스위즐 → title 에 "모두에게서 삭제" 또는
//                          "삭제" 가 포함되고 handler 가 실행되면 `[Vanish][ui] alertAction title=…` (최대 40회).
//                        — 설정 화면 버전 표기 "Vanish 1.8".
//                  · v19: v18 실기기 로그에서 `[Vanish][ui] alertAction title=모두에게서 삭제` 가 정확히 포착 →
//                        '모두에게서 삭제' 확인 버튼이 실제로 눌린 순간을 저장 지점으로 확정.
//                        — UIWindow -sendEvent: 스위즐: event.type == UIEventTypeTouches 이고
//                          UITouchPhaseBegan 인 터치가 있으면 touch.view 에서 슈퍼뷰 체인을 올라가
//                          클래스명에 ChatBubble 또는 BubbleCell 이 포함된 가장 가까운 셀을 찾아
//                          VNCellBubbleMessage → VNMediaRecordFromMessage 로 (chatId, logId, kind) 를
//                          전역(vnLastTouchedChatId/LogId/Kind/Time)에 기억한다.
//                          (kind 는 셀이나 현재 뷰컨트롤러 클래스명에 OpenChat 이 있으면 1)
//                        — UIAlertAction +actionWithTitle:style:handler: 훅: title 에 '모두에게서 삭제' 가
//                          포함되고 handler 가 실행되는 순간, 마지막 터치가 30초 이내이면
//                          vn_persist_deleted_id(chat, log) + vn_trigger_badge_refresh()
//                          (메인큐 즉시 + 0.15초 + 0.5초 뒤 한 번 더) + `[Vanish][ui] persisted self-delete …`.
//                        — v18 의 [notif-chat]·[notif-logid]·[notif-loco]·[notif] 노이즈 로그와
//                          MimicSubmenuHandler/deleteMenuAction 진단 훅 제거(삭제 알림 저장 경로는 유지).
//                        — 설정 화면 버전 표기 "Vanish 1.9".
//                  · v20: v19 실기기 로그에서 `[Vanish][ui] alertAction title=모두에게서 삭제` 는 찍혔지만
//                        `[Vanish][ui] touch` 가 하나도 없음 → VNFindBubbleCellFromView 가 슈퍼뷰 체인을
//                        올라가다 이름에 ChatBubble 이 들어간 내부 UIView(ChatBubble.BubbleStatusStackView 등)에서
//                        조기 반환 → VNCellBubbleMessage 실패.
//                        — VNFindBubbleCellFromView: UITableViewCell/UICollectionViewCell 이면서 클래스명에
//                          BubbleCell 또는 ChatBubble 이 들어간 뷰만 셀로 인정하고 계속 올라간다.
//                        — VNWindowSendEvent: 셀을 못 찾으면 좌표 기반 폴백 — UIWindow 서브뷰 트리의
//                          UITableView/UICollectionView visibleCells 중 터치 좌표를 품은 BubbleCell 을 찾는다
//                          (팝업·버튼(UIControl) 위 터치는 건너뜀).
//                        — UIWindow 서브클래스가 sendEvent: 를 재정의해도 잡히도록 VNHookDeletion 에서
//                          UIApplication.windows + connectedScenes(UIWindowScene.windows) 의 실제 클래스를 훅하고,
//                          창/씬 알림·첫 터치에서도 새 창 클래스를 훅한다.
//                        — 설정 화면 버전 표기 "Vanish 2.0".
//                  · final: v20 동작 로직은 그대로 두고 진단 수집만 전면 제거.
//                        — 흔들기 메뉴 '정보' 섹션에서 [진단 로그 복사] 행 제거(버전·적용 중인 패치 2행만).
//                        — VNDiagAdd 인메모리 링 버퍼(240줄)·VNDiagCopyText·VNDiagSubviewsSummary 및
//                          [diag][badge]/[diag][oc]/[diag][chatlist] 진단 블록 전부 제거.
//                        — VNLog 는 no-op 으로 경량화(분산 로그 출력 없음). 부팅 완료 시 NSLog 1줄만.
//                        — 설정 화면 버전 표기 "Vanish 1.0 (Final)".
//                  · final-fast: 시작(콜드 스타트) 경로 최적화 — 기능 동작은 final 과 동일.
//                        — (1) vn_deleted_store_load(): constructor 동기 호출 → 메인큐 dispatch_async 블록 첫머리
//                          (VNHookMediaBadge 보다 먼저) 로 이동. @autoreleasepool + NSString rangeOfString/substring
//                          대신 UTF-8 C 문자열 strtoll 파싱, 메모리 링 적재는 잠금 1회 배치(vn_media_load_batch)로
//                          O(n) 중복 스캔 제거(2,000건 × 2회 = 최대 4,000회의 O(n) 스캔 → 0회).
//                        — (2) VNInstallSQLHooks(): 심볼 8개 × 이미지 2개 = 최대 16회의 전체 __got 스캔을
//                          이미지당 1회(vn_rebind_image_batch)로 합침. 본문 __got 37,646칸 × 8회 → × 1회,
//                          주소 비교가 빗나간 심볼은 이미지의 chained-fixups imports 표(vn_image_import_mask)로
//                          import 여부를 먼저 확인해, import 하지 않는 심볼의 dladdr 전수 폴백을 생략한다
//                          (본문: prepare_v2/v3·bind_int64·bind_text 4심볼 × 37,646칸 = 150,584회 dladdr → 0회,
//                           GRDB: prepare × 1,130칸 = 1,130회 → 0회). 표를 못 읽을 때만 예전 dladdr 폴백.
//                        — (3) VNHideAds(): NSArray 리터럴 33개(서브 배열·문자열) 할당 → 정적 C 표(objc_getClass/
//                          sel_registerName). VNHookCryptoDecrypt(): NSClassFromString/NSSelectorFromString →
//                          objc_getClass/sel_registerName.
//                        — (4) 터치 경로: VNOrigFor 를 (Class,SEL) C 표 조회로 바꿔 sendEvent·높이 질의마다 하던
//                          NSString 키 생성 제거, VNIsBubbleCellView/VNTouchIsOnPopupOrControl/VNWindowHookSeen 을
//                          C 문자열·Class 포인터 비교로. (채팅 화면 판별 조기 가드는 확실성이 없어 넣지 않음)
//                        — VNLog 를 매크로 no-op 으로 바꿔 인자식(NSStringFromClass 등) 평가도 제거. 부팅 완료 NSLog 1줄 유지.
//                        — 설정 화면 버전 표기 "Vanish 1.0 (Fast)".
//                  · v21 (2026-12-22): 배지 위치 수정 + 설정 카드 젤리 팝 + 흔들기 외 열기 제스처.
//                        — (1) hasStatus == NO(같은 분 연속 발송 등으로 시간 생략) 말풍선 [삭제됨] 배지:
//                          VNMediaBadgeFindBubbleTarget 추가 — MessageCellView/Bubble/Balloon/TextMessageCellView 등
//                          버블류 클래스 또는 텍스트 라벨을 품은 전체 폭 아닌(cw*0.86 이하) 24×20 초과 뷰를 찾아
//                          보낸 말풍선 x = target.x - bw - 6 / 받은 말풍선 x = target.maxX + 6.
//                          시간이 있는(hasStatus == YES) 말풍선 배치는 기존 그대로(시간 바로 위).
//                        — (2) 설정 카드: UIModalPresentationPageSheet → UIModalPresentationCustom +
//                          transitioningDelegate(VNSettingsTransitionDelegate) + VNJellyAnimator(9번 리퀴드 젤리 팝):
//                          가운데 카드(폭 최대 350 · 모서리 24 · shadowPath 그림자) + 어두운 UIVisualEffectView 블러
//                          페이드 인 + 바깥 탭 닫기. 0.45 → (1.12,0.88) → (0.95,1.06) → (1.03,0.98) → identity(0.62초),
//                          완료 시 CGAffineTransformIdentity 정착(shouldRasterize 없음 — @3x 선명).
//                        — (3) 흔들기 외 설정 열기: 상단 110pt 0.6초 길게 누르기(UIControl 제외) + 세 손가락 두 번 탭.
//                          cancelsTouchesInView=NO·delaysTouchesBegan=NO·shouldReceiveTouch 위치 제한으로
//                          일반 터치/말풍선 롱프레스/스크롤과 비충돌. 윈도우가 key 가 된 뒤에만 지연 설치
//                          (constructor 동기/메인큐 추가 UI 객체 생성 없음).
//                        — 설정 화면 버전 표기 "Vanish 1.1 (Fast)".
//                  · v22 / 1.2 (2026-12-22): 연속 말풍선(hasStatus == NO) [삭제됨] 배지 위치 재수정.
//                        — (1) 26.11.1 실측 ChatBubble 클래스 구조 기반 4단계 타깃: ① BubbleContainerView.bubbleView
//                          (없으면 자기 자신) ② AutolayoutBubbleBackgroundView > BubbleBackgroundView >
//                          FeedBubbleBackgroundView(hidden==NO && alpha>0.01 && w>20 && h>16 && w<=cw*0.90)
//                          ③ ChatTextView/TextMessageView 의 textLabel(또는 내부 비-배지 UILabel 합집합) + 좌우 12pt
//                          ④ 컨테이너 안 비-배지·비-시간·비-프로필 콘텐츠(UILabel/UIImageView/ChatTextView) bounding box.
//                          cw - 72.0 고정 폴백 제거. BFS 1024 · depth 16 · 자식 64 완화(부모 폭 0이어도 자식 탐색).
//                        — (2) hasStatus==NO 세로: y = target.maxY - bh - 2 (말풍선 하단 정렬).
//                        — (3) willDisplayCell 즉시 + 메인큐 다음 틱 + 0.05초 뒤 3회 배치(kVNMediaBadgeKey == expectLog 검사).
//                        — (4) 9번 리퀴드 젤리 팝 · 상단 110pt 0.6초 길게 누르기 · 세 손가락 두 번 탭 · hasStatus==YES ·
//                          미디어 말풍선 배치 · VanishInit 경량 초기화는 그대로 유지.
//                        — 설정 화면 버전 표기 "Vanish 1.2 (Fast)".
//                  · Undo 1.0 (Fast) (2026-12-24): 표시 이름 변경 Vanish → Undo (설정 시트 헤더 "Undo", 버전 "Undo 1.0 (Fast)").
//                        내부 NSUserDefaults 키(vanish.*)·dylib 파일명(Vanish.dylib)·심볼은 그대로 유지.
//                  · Undo 1.1-test (Fast) (2026-12-26): 26.11.2 테스트 빌드 (설정 화면 버전 "Undo 1.1-test (Fast)").
//                        (1) ChatListADCollectionCell.preferredLayoutAttributesFittingAttributes: 훅 추가 — 원본 반환
//                            UICollectionViewLayoutAttributes 의 frame.size.height = 0 (width 유지) → 채팅 목록 중간
//                            listAD 66pt 공백 제거. 스냅샷/아이템 개수는 건드리지 않음.
//                        (2) 중복 보이스톡 광고 콜백 훅 2개 제거(VTNativeAdManager nativeAdLoaderDidReceiveAd:,
//                            VTAdView adViewDidReceiveAd:) → 보이스톡 모듈 무간섭.
//                        (3) [테스트] VTCallKitManager provider:performEndCallAction: 훅 — 원본 호출 후 0.35초 뒤
//                            isComplete == NO 이면 [action fulfill] 1회(CallKit 미링크, respondsToSelector 호출).
//                        내부 NSUserDefaults 키(vanish.*)·dylib 파일명(Vanish.dylib)·심볼은 그대로 유지.
//                  · Undo 1.1 (Fast) (2026-12-27): 표시 문자열을 "Undo 1.1 (Fast)" 로 정리(동작 동일).
//                  · Undo 1.2 (Fast) (2026-12-28): 흔들기 팝업을 다크 글라스 UI 로 전면 개편.
//                        — 흰 설정 테이블 카드를 다크 글라스 카드로 교체, 미니앱 시안 work/undo_popup_themes/index.html 의
//                          10종 테마(오로라·골드·네온·홀로·젤리·크롬·오션·매트릭스·스페이스·선셋, 기본 space 스페이스 워프)를
//                          UIKit + CoreAnimation(QuartzCore) 으로 구현. 테두리 회전·광택 스윕·별빛 트윙클·워프 스트릭·
//                          매트릭스 스캔라인·글리프 낙하·물방울 상승·크롬 슬라이드·네뷸라 블롭·holo 3D 기울이기.
//                        — 헤더 '테마' 스와치 서랍(5열×2행) + 푸터 ‹ 테마명 › 순환 스위처 추가,
//                          선택 테마는 클론 번들별 NSUserDefaults("vanish.popup.theme.v1") 에 저장.
//                        — 기존 토글 5개·안내 3행·동작·내부 키·Undo 1.1 훅(66pt 공백·보이스톡 콜백 제거·CallKit 0.35s 폴백) 그대로 유지.
//                        — 표시 버전 "Undo 1.2 (Fast)". 빌드 워크플로에 -framework QuartzCore 추가(공개 프레임워크).
//                  · Undo 1.2.1 (Fast) (2026-12-28): Undo 1.2 실기기 제보 버그 수정 — 표시 버전 "Undo 1.2.1 (Fast)".
//                        — (1) 스위치 늘어짐 수정: VNSettingRowView 의 VNGlassSwitch 에 폭 48·높이 28 필수 제약 + hugging/compression resistance Required,
//                              knobFrame 은 실제 bounds 폭에서 계산(_on ? width-25 : 3) — 어떤 레이아웃 패스에서도 오른쪽/왼쪽 끝에 고정.
//                        — (2) 등장 애니메이션을 미니앱 시안(index.html)과 일치: flipPop(rotateX 26°·rotateY -18°·scale 0.82·translateY 24 → 55% 오버슈트 → identity, 0.58s) /
//                              jellyPop(scale(0.68,1.24)→(1.06,0.94)→(0.97,1.03)→(1.015,0.99)→identity, 0.62s) 키프레임 + 구간별 CSS cubic-bezier.
//                              CSS `.popup-zone { perspective: 1100px }` 와 동일하게 부모 레이어 sublayerTransform.m34 = -1/1100, 카드 alpha 0.14s·블러 0.22s ease-out.
//                        — (3) 첫 열림 파티클 버스트를 전환 시작 직후(0.09s)로 당김. (4) 헤더 부제목 adjustsFontSizeToFitWidth(minimumScaleFactor 0.72)로 말줄임 제거.
//                        — 테마 10종·스위처·내부 키·Undo 1.1 훅·오프셋 그대로.
//                  · Undo 1.2.2 (Fast) (2026-12-28): Undo 1.2.1 실기기 제보 2건 — 표시 버전 "Undo 1.2.2 (Fast)".
//                        — (1) 3D 깊이 클리핑 수정: 카드를 투명 무대 뷰(_cardStageView = VNCardStageView) 안에 넣고 원근(m34 = -1/1100)은
//                              무대 레이어에만 적용. self.view.layer.sublayerTransform 은 항상 identity — blurView(z -500)·ambientHost(z -200)·
//                              burstHost(z 600) 가 카드와 같은 3D 공간에 끼어들어 카드가 대각선으로 잘리거나 삼켜지던 문제(f_06/f_07) 제거.
//                              cardShadowView.layer.zPosition = 500. 무대 hitTest 는 카드 바깥 터치를 통과시켜 배경 탭 닫기 유지.
//                              등장/퇴장 완료·viewDidDisappear 에서 무대 sublayerTransform·카드 transform 을 VN3DIdentity() 로 원복(resetCardStageTransform).
//                        — (2) 상단 미니멀 정리: 헤더 왼쪽은 U 로고 배지만(_titleLabel·_subLabel 제거), 오른쪽 테마 필+× 유지.
//                              푸터는 Fast · v26.11.2 그대로, 정보 행 버전은 "Undo 1.2.2 (Fast)".
//                        — (3) _burstHost 는 무대 위(self.view 마지막 서브뷰) zPosition 600 · clipsToBounds NO — 열림 파티클이 카드 위로 선명하게 보이도록.
//                        — 스위치(48×28)·테마 10종·스위처·내부 키·Undo 1.1 훅·오프셋 그대로.
//                  · Undo 1.2.3 (Fast) (2026-12-28): Undo 1.2.2 실기기 제보 4건 수정 — 표시 버전 "Undo 1.2.3 (Fast)".
//                        — (1) 열림 2.2배 확대 버그: 1.2.2 무대(cardStageView).layer.sublayerTransform.m34 = -1/1100 와
//                              cardShadowView.layer.zPosition = 500 조합이 카드를 1/(1-500/1100)=1.83배(회전 z 오프셋까지 겹치면 ~2.4배)로
//                              투영 → 열림 내내 화면 밖으로 잘리다 애니메이션 완료 때 sublayerTransform 을 identity 로 되돌리며 1.0배로 스냅(f_06~f_09).
//                              m34 원근을 전면 제거(무대·self.view sublayerTransform 항상 identity, cardShadowView zPosition 0)하고
//                              열림 팝을 UIView animateKeyframes + cardShadowView.transform(CGAffineTransform) 만으로 구현
//                              (flip 계열 0.48s: 0.80/ty+28 → 1.035/ty-4 → identity · jelly 계열 0.56s 스쿼시&스트레치).
//                        — (2) 열림 버스트 0초 소멸: spawnBurstForTheme: 의 CATransaction completionBlock 이 커밋 직후 실행되어
//                              파티클 레이어를 즉시 제거하던 문제 — completionBlock 제거, 스포너가 최대 수명(maxLife)을 반환해
//                              dispatch_after(maxLife+0.15s, token 검사) 로 정리. 카드 rect 미확정 시에도 화면 중앙 폴백으로 조용히 포기하지 않음.
//                        — (3) 섹션 헤더 "보호" → "기능". 스크롤 뷰 상단이 흐려지던 원인은 iOS 26+ UIScrollView 시스템 스크롤 엣지 이펙트
//                              (UIScrollEdgeEffect) — top/bottom/left/rightEdgeEffect.setHidden:YES 로 비활성화(respondsToSelector 가드, iOS 26 미만 no-op).
//                        — (4) VNCAConstString 심볼명 오타 수정: kCAGradientLayerConic/Axial/Radial, kCAAlignmentCenter
//                              (dlsym 실패로 폴백 문자열 "conic"/"center" 등이 쓰이던 것).
//                        — 스위치(48×28)·테마 10종·스위처·내부 키·Undo 1.1 훅·오프셋 그대로.
//                  · Undo 1.2.4 (Fast) (2026-12-28): Undo 1.2.3 실기기 제보 — 실행 직후 오픈채팅 표에서 '댓글 모아보기'가 슉 올라오던 움직임 제거.
//                        표시 버전 "Undo 1.2.4 (Fast)".
//                        — (1) 원인: VNOCScheduleHeightRefresh 의 [t beginUpdates]/[t endUpdates] 가 UIKit 기본 애니메이션(~0.3s)으로
//                              광고 행(ChatsListAdCell, 66pt)을 접어 그 아래 '댓글 모아보기'가 서서히 올라왔다
//                              (17-28-23 녹화 24~34프레임: 행 피치 172→88.3px, 약 10프레임 = 0.33s).
//                              → [UIView performWithoutAnimation:^{ beginUpdates; endUpdates; layoutIfNeeded; }] + CATransaction begin/setDisableActions:YES/commit
//                                로 움직임 없이 같은 턴에 즉시 접힘. reloadRowsAtIndexPaths: 는 계속 쓰지 않는다(diffable 스냅샷 충돌).
//                                window == nil 가드 · vnOpenChatRefreshPending 합침 · 상한 256 · @try/@catch 유지.
//                        — (2) 간격 실측(590×1280 원본 녹화): 광고 행 삽입 전(17~23프레임) 행 피치 88.23px/88.28px,
//                              접힘이 끝난 뒤(40~72프레임) 88.24px/88.26px — 같다. f_05(540×1172)의 80.82 vs 81.79px 차이는
//                              애니메이션 꼬리(프레임 34~35) 때문이었고 최종 상태는 등간격. heightForRow / estimatedHeightForRow 의 0.0 반환 유지.
//                        — (3) didMoveToWindow 보완 훅에 _TtC9KakaoTalk15ChatsListAdCell 추가(오픈채팅 1-2 광고 행, 66pt).
//                              기존 OpenChatsFeedADTableViewCell 훅과 같은 VNOCAdCellDidMoveToWindow 사용 — 이름 기반 판별이고 UITableView 체인이 없으면 무동작.
//                        — (4) 그 외 1.2.3 의 기능(테마 10종·스위치 48×28·스위처·내부 키·Undo 1.1 훅·오프셋)은 그대로 유지.
//  3) 흔들기 메뉴: 기기 흔들기(UIEventSubtypeMotionShake)로 Vanish 설정 시트를 연다.
//                  다크/라이트 자동 대응, UISwitch 토글, 설정은 NSUserDefaults 에 저장.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

#include <ctype.h>
#include <stdarg.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <math.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>

#pragma mark - 활성 조건

static NSString *const kVanishPrefix   = @"vanish.";
static NSString *const kKeyAdsHidden   = @"vanish.ads.hidden";
static NSString *const kKeyShakeMenu   = @"vanish.shake.enabled";
static NSString *const kKeyHaptics     = @"vanish.shake.haptics";
static NSString *const kKeySetupDone   = @"vanish.setup.done";
static NSString *const kKeyProjection  = @"vanish.deleted.projection";
static NSString *const kKeyBadge       = @"vanish.deleted.badge";
static NSString *const kKeyDeletedIds  = @"vanish.deleted.ids.v1";   // (v17) 실시간 삭제 (chatId:logId) 영구 저장
static NSString *const kKeyPopupTheme = @"vanish.popup.theme.v1";   // (Undo 1.2) 팝업 테마 키 (클론 번들별)

static BOOL VNIsKakaoTalk(void) {
    NSString *bid = [NSBundle mainBundle].bundleIdentifier ?: @"";
    // 일반판(com.iwilab.KakaoTalk) 및 공존판(com.iwilab.KakaoTalk3 …) 모두 포함.
    return [bid hasPrefix:@"com.iwilab.KakaoTalk"];
}

static BOOL VNBool(NSString *key, BOOL fallback) {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:key];
    return v ? [v boolValue] : fallback;
}

static void VNSetBool(NSString *key, BOOL value) {
    [[NSUserDefaults standardUserDefaults] setBool:value forKey:key];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

static IMP VNAddOverride(Class cls, SEL sel, IMP newIMP);   // 아래(흔들기 절)에서 정의

#pragma mark - 0) 로그 헬퍼 (final — 진단 링 버퍼 없음 · VNLog no-op)

// 최종본: 런타임 진단 링 버퍼·진단 로그를 두지 않는다. 남아 있는 VNLog 호출은 no-op.
// (final-fast) 함수 호출 대신 매크로 no-op 으로 바꿔 인자식(NSStringFromClass 등) 평가 비용까지 없앤다.
#define VNLog(...) ((void)0)

#pragma mark - 1) 광고 숨김

static void VNNoopIMP(id self, SEL _cmd, ...) {
    // 인자·반환값을 모두 무시한다(void 반환 셀렉터 전용).
}

static BOOL VNNoopBoolIMP(id self, SEL _cmd, ...) {
    return NO;
}

// (final-fast) 광고 로더 훅 표 — NSArray 리터럴(서브 배열·문자열 객체 33개) 할당 대신 정적 C 표.
//   항목 = { 런타임 클래스명, 셀렉터명, BOOL 반환 여부(true=@"B", false=@"v") }
typedef struct {
    const char *cls;
    const char *sel;
    BOOL        returnsBool;
} vn_ad_hook_spec;

// (final-fast) ASCII 대소문자 무시 부분 문자열 — localizedCaseInsensitiveContainsString 의 할당 없는 대체.
//   (vn_lc 는 아직 정의 전이라 여기서는 로컬 ASCII 소문자 변환을 쓴다.)
static BOOL VNCStrContainsCI(const char *hay, const char *needle) {
    if (!hay || !needle) return NO;
    size_t nl = strlen(needle);
    if (nl == 0) return YES;
    size_t hl = strlen(hay);
    if (hl < nl) return NO;
    for (size_t i = 0; i + nl <= hl; i++) {
        size_t j = 0;
        while (j < nl) {
            unsigned char a = (unsigned char)hay[i + j];
            unsigned char b = (unsigned char)needle[j];
            if (a >= 'A' && a <= 'Z') a = (unsigned char)(a + 32);
            if (b >= 'A' && b <= 'Z') b = (unsigned char)(b + 32);
            if (a != b) break;
            j++;
        }
        if (j == nl) return YES;
    }
    return NO;
}

static BOOL VNHookNoopC(const char *className, const char *selName, BOOL returnsBool) {
    if (!className || !selName) return NO;
    Class cls = objc_getClass(className);
    if (!cls) return NO;
    Method m = class_getInstanceMethod(cls, sel_registerName(selName));
    if (!m) return NO;
    method_setImplementation(m, returnsBool ? (IMP)VNNoopBoolIMP : (IMP)VNNoopIMP);
    return YES;
}

static IMP VNOrigFor(id obj, SEL sel);       // 아래(1-b 절)에서 정의 — v12 클래스명 기반 숨김 훅용 전방 선언
static void VNHookMethod(Class cls, SEL sel, IMP newIMP);

// (v12) 클래스명 대소문자 무시 매칭 — 26.11.1 은 Swift 클래스명에 Bizboard/ChatsListAdCell 처럼
//   대소문자가 섞여 있다(TalkAppBase.BizboardCollectionCell, KakaoTalk.ChatsListAdCell).
static BOOL VNClassLike(NSString *cn, NSArray<NSString *> *needles) {
    if (cn.length == 0) return NO;
    for (NSString *n in needles) {
        if (n.length && [cn localizedCaseInsensitiveContainsString:n]) return YES;
    }
    return NO;
}

// (v12) 클래스명 기반 광고/비즈보드 셀 숨김 훅 — didMoveToSuperview 에서 hidden/clipsToBounds.
//   (레이아웃 높이는 건드리지 않는다: 높이는 섹션 레이아웃이 정하고, 여기서는 화면에서만 숨긴다.)
static void VNAdCellDidMoveToSuperviewHide(id self, SEL _cmd) {
    IMP orig = VNOrigFor(self, _cmd);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    if ([self isKindOfClass:[UIView class]]) {
        UIView *v = (UIView *)self;
        if (v.window || v.superview) {
            v.hidden = YES;
            v.clipsToBounds = YES;
        }
    }
}

// (Undo 1.1-test) 채팅 목록 인라인 광고 셀(ChatListExtraItem.listAD) 66pt 공백 제거 —
//   self-sizing 셀의 preferredLayoutAttributesFittingAttributes: 반환값에서 height 만 0 으로 바꾼다(width 유지).
//   원본 구현을 먼저 호출한 뒤 반환된 UICollectionViewLayoutAttributes 의 frame 만 수정한다.
static UICollectionViewLayoutAttributes *VNChatListADFittingAttributes(id self, SEL _cmd, UICollectionViewLayoutAttributes *attrs) {
    IMP orig = VNOrigFor(self, _cmd);
    UICollectionViewLayoutAttributes *res = nil;
    if (orig) {
        res = ((UICollectionViewLayoutAttributes *(*)(id, SEL, UICollectionViewLayoutAttributes *))orig)(self, _cmd, attrs);
    }
    if (res) {
        CGRect f = res.frame;
        if (f.size.height != 0.0) {
            f.size.height = 0.0;
            res.frame = f;
        }
    }
    return res;
}

static int VNHideAds(void) {
    // (a) SDK 로더: 요청 자체를 막는다(트래킹/과금 요청 없음).
    //     ※ BizBoardProvider -loadWithUserObject:contentObject:duplicateKey: /
    //        -firstLoadWithDuplicateKey: 는 v3 에서 뺐다. 이 둘을 막으면 비즈보드
    //        기반 화면(카톡이벤트·지역 비즈보드)의 콘텐츠 로딩 자체가 시작되지 않아
    //        "알 수 없는 오류로 페이지를 로딩할 수 없습니다." 가 떴다.
    static const vn_ad_hook_spec kVNHooks[] = {
        // AdFit 네이티브/배너 계열
        { "_TtC7AdFitPM19AdFitNativeAdLoader",    "loadAdWithKeyword:regionId:duplicateKey:", NO },
        { "_TtC7AdFitPM18FriendFeedAdLoader",     "loadAdWithPosition:",                     NO },
        { "_TtC7AdFitPM23ShortFormNativeAdLoader", "loadAdWithPosition:",                    NO },
        { "_TtC7AdFitPM22AdFitQuickViewAdLoader", "loadAdWithKeyword:regionId:",             NO },
        { "_TtC7AdFitPM11NasAdLoader",            "loadAd",                                  NO },
        { "_TtC7AdFitPM14ThreadAdLoader",         "loadAd",                                  NO },
        // · v4: _TtC7AdFitPM17BrandChipAdLoader -loadAd 훅은 뺐다.
        //   브랜드칩 로더를 막으면 '지금 → 카톡이벤트' 페이지가 기본 폴백 로딩에 실패해
        //   "알 수 없는 오류로 페이지를 로딩할 수 없습니다." 가 뜬다.
        { "_TtC7AdFitPM18AdFitFocusAdLoader",     "loadAd",                                  NO },
        { "_TtC7AdFitPM17AdFitBannerAdView",      "loadAd",                                  NO },
        { "_TtC7AdFitPM23AdFitGlobalBannerAdView", "loadAd",                                 NO },
        { "_TtC7AdFitPM14BizBoardAdView",         "loadAd",                                  NO },
        // (b) 카카오톡·각 모듈 델리게이트: 혹시 다른 경로로 광고가 와도 화면에 붙이지 않는다.
        // 채팅 탭
        { "_TtC9KakaoTalk18ChatsListAdService",                     "nativeAdLoaderDidReceiveAd:", NO },
        { "_TtC9KakaoTalk20ChatsBizboardManager",                   "bizBoardProviderDidReceiveAd:", NO },
        { "_TtC11TalkAppBase15BizboardManager",                     "bizBoardProviderDidReceiveAd:", NO },
        // 오픈채팅 탭
        { "_TtC9KakaoTalk24OpenChatsBizboardManager",               "bizBoardProviderDidReceiveAd:", NO },
        { "_TtC9KakaoTalk27OpenChatsTabBizboardManager",            "bizBoardProviderDidReceiveAd:", NO },
        { "_TtC8OpenLinkP33_1DB0A36F79B52207651242425005DB9B27OpenChatListBannerAdService", "nativeAdLoaderDidReceiveAd:", NO },
        { "_TtC8OpenLink27OpenChatFeedAdCellViewModel",             "threadAdLoaderDidReceiveAd:", NO },
        // 친구 탭 / 친구 피드
        { "_TtC23FriendsFeedPresentation32FriendsListGlobalBizboardManager", "adViewDidReceiveAd:", NO },
        { "_TtC23FriendsFeedPresentation34FriendsBirthdayListBizboardManager", "nativeAdLoaderDidReceiveAd:", NO },
        { "_TtC17FriendsFeedDomain21FriendBizboardManager",         "bizBoardProviderDidReceiveAd:", NO },
        { "_TtC17FriendsFeedDomain25FriendListBizboardManager",     "bizBoardProviderDidReceiveAd:", NO },
        { "_TtC15FriendsFeedDataP33_833E56AAC4A2454FD0B5AFA8BEFB5F9517FeedADLoadHandler", "friendFeedAdLoaderDidReceiveAd:", NO },
        // 더보기 탭
        { "_TtC9KakaoTalk30MoreTabLocalBizboardADProvider",         "nativeAdLoaderDidReceiveAd:", NO },
        { "_TtC9KakaoTalk30MoreTabLocalBizboardADProvider",         "nativeAdLoaderDidReceiveAds:", NO },
        { "_TtC9KakaoTalk23MoreTabNativeADProvider",                "nativeAdLoaderDidReceiveAd:", NO },
        { "_TtC9KakaoTalk23MoreTabNativeADProvider",                "nativeAdLoaderDidReceiveAds:", NO },
        // 전역 배너 / 기타 탭
        { "_TtC9KakaoTalk21GlobalBizboardManager",                  "adViewDidReceiveAd:", NO },
        { "_TtC16ShortFormTabDataP33_3084A0625F7B2C07971A8A4421FE874E17ShortFormADLoader", "shortFormNativeAdLoaderDidReceiveAd:", NO },
        // · v4: BrandChipADLoaderSDKWrapper -brandChipAdLoaderDidReceiveAd: 훅도 뺐다.
        //   (위 BrandChipAdLoader 훅과 한 쌍 — 수신 콜백을 막으면 로더가 끝나지 않아
        //    카톡이벤트 페이지가 오류로 떨어진다.)
        { "_TtC10PlusFriend24PlusFriendDataController",             "nativeAdLoaderDidReceiveAds:", NO },
        // · Undo 1.1-test: 보이스톡 광고 콜백 훅 2개 제거(VTNativeAdManager nativeAdLoaderDidReceiveAd: ·
        //   VTAdView adViewDidReceiveAd:) — 보이스톡 모듈에 훅을 하나도 걸지 않는다.
    };
    int hooked = 0;
    for (size_t i = 0; i < sizeof(kVNHooks) / sizeof(kVNHooks[0]); i++) {
        if (VNHookNoopC(kVNHooks[i].cls, kVNHooks[i].sel, kVNHooks[i].returnsBool)) hooked++;
    }
    // (v12) 클래스명 기반(대소문자 무시) 광고/비즈보드 셀 숨김 — TalkAppBase.BizboardCollectionCell /
    //   KakaoTalk.ChatsListAdCell / ChatListADCollectionCell. 아래쪽 광고 로더 훅과 별개로,
    //   이미 만들어진 셀이 화면에 붙는 순간 hidden 처리한다.
    int classHooks = 0;
    Class cs = objc_getClass("_TtC11TalkAppBase22BizboardCollectionCell");
    for (Class c = cs; c; c = class_getSuperclass(c)) {   // 서브클래스(WithoutSoundManager 등)까지 훑는다
        const char *nm = class_getName(c);
        if (!nm) break;
        if (!(VNCStrContainsCI(nm, "BizboardCollectionCell") || VNCStrContainsCI(nm, "ChatsListAdCell") ||
              VNCStrContainsCI(nm, "ChatListADCollectionCell"))) continue;
        SEL sel = sel_registerName("didMoveToSuperview");
        if (class_getInstanceMethod(c, sel)) {
            VNHookMethod(c, sel, (IMP)VNAdCellDidMoveToSuperviewHide);
            classHooks++;
        }
        break;
    }
    static const char *kAdCells[] = { "_TtC9KakaoTalk15ChatsListAdCell", "_TtC9KakaoTalk24ChatListADCollectionCell" };
    for (size_t i = 0; i < sizeof(kAdCells) / sizeof(kAdCells[0]); i++) {
        Class c = objc_getClass(kAdCells[i]);
        if (!c) continue;
        SEL sel = sel_registerName("didMoveToSuperview");
        if (class_getInstanceMethod(c, sel)) {
            VNHookMethod(c, sel, (IMP)VNAdCellDidMoveToSuperviewHide);
            classHooks++;
        }
        // (Undo 1.1-test) ChatListADCollectionCell 은 높이도 0 으로 — 채팅 목록 중간 listAD 66pt 공백 제거.
        //   이 클래스는 preferredLayoutAttributesFittingAttributes: 를 직접 구현하지 않아 class_addMethod 로 추가되고,
        //   타입 인코딩은 class_getInstanceMethod(= UICollectionViewCell/UICollectionReusableView 구현) 에서 얻는다.
        if (VNCStrContainsCI(kAdCells[i], "ChatListADCollectionCell")) {
            SEL fitSel = @selector(preferredLayoutAttributesFittingAttributes:);
            if (class_getInstanceMethod(c, fitSel)) {
                VNHookMethod(c, fitSel, (IMP)VNChatListADFittingAttributes);
                classHooks++;
            }
        }
    }
    (void)classHooks;
    // (v4) 시작 경로에서는 로그를 찍지 않는다 — 요약은 메인큐로 미뤄 한 번만.
    return hooked;
}

#pragma mark - 1-b) 런타임 메서드 훅 도우미

// (final-fast) (Class, SEL) → 원본 IMP 고정 C 표.
//   기존 VNOrigFor 는 호출될 때마다(터치 sendEvent · 셀 높이 질의 · willDisplayCell 등 핫패스)
//   [NSString stringWithFormat:@"%p|%@", …] 키를 새로 만들었다. 훅 대상은 수십 개뿐이므로
//   포인터 비교 표에서 찾고, 표가 가득 차면 기존 NSDictionary 경로로 폴백한다.
#define VN_ORIG_FAST_MAX 256

typedef struct {
    Class cls;
    SEL   sel;
    IMP   imp;
} vn_orig_entry;

static vn_orig_entry vnOrigFast[VN_ORIG_FAST_MAX];
static int vnOrigFastCount = 0;   // 항목을 다 채운 뒤 release-store 로만 증가

static NSMutableDictionary<NSString *, NSValue *> *VNOrigIMPMap(void) {
    static NSMutableDictionary *m;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ m = [NSMutableDictionary dictionary]; });
    return m;
}

static void VNOrigStore(Class cls, SEL sel, IMP imp) {
    if (!cls || !sel || !imp) return;
    int n = __atomic_load_n(&vnOrigFastCount, __ATOMIC_ACQUIRE);
    for (int i = 0; i < n; i++) {
        if (vnOrigFast[i].cls == cls && vnOrigFast[i].sel == sel) {
            vnOrigFast[i].imp = imp;
            return;
        }
    }
    if (n < VN_ORIG_FAST_MAX) {
        vnOrigFast[n].cls = cls;
        vnOrigFast[n].sel = sel;
        vnOrigFast[n].imp = imp;
        __atomic_store_n(&vnOrigFastCount, n + 1, __ATOMIC_RELEASE);
        return;
    }
    VNOrigIMPMap()[[NSString stringWithFormat:@"%p|%@", (void *)cls, NSStringFromSelector(sel)]]
        = [NSValue valueWithPointer:imp];
}

static IMP VNOrigFor(id obj, SEL sel) {
    // 훅을 건 클래스를 찾아 그 클래스의 원래 IMP 를 돌려준다.
    // (서브클래스가 상속해서 부르는 경우까지 대응하려고 체인을 따라 올라간다)
    int n = __atomic_load_n(&vnOrigFastCount, __ATOMIC_ACQUIRE);
    if (n > 0 && sel) {
        for (Class c = object_getClass(obj); c; c = class_getSuperclass(c)) {
            for (int i = 0; i < n; i++) {
                if (vnOrigFast[i].cls == c && vnOrigFast[i].sel == sel) return vnOrigFast[i].imp;
            }
        }
    }
    if (n < VN_ORIG_FAST_MAX) return NULL;   // 표에 전부 들어 있음 — 폴백 사전은 비어 있다
    for (Class c = object_getClass(obj); c; c = class_getSuperclass(c)) {
        NSString *k = [NSString stringWithFormat:@"%p|%@", (void *)c, NSStringFromSelector(sel)];
        NSValue *v = VNOrigIMPMap()[k];
        if (v) return [v pointerValue];
    }
    return NULL;
}

static void VNHookMethod(Class cls, SEL sel, IMP newIMP) {
    if (!cls) return;
    IMP prev = VNAddOverride(cls, sel, newIMP);
    if (prev) VNOrigStore(cls, sel, prev);
}

#pragma mark - 1-c) (Undo 1.1-test) CallKit 종료 액션 0.35초 안전 폴백 (테스트)

// 26.11.2 실측: _TtC9VoiceTalk16VTCallKitManager -provider:performEndCallAction: (타입 인코딩 v32@0:8@16@24).
//   원본(Swift) 구현을 먼저 그대로 호출한 뒤, 0.35초 뒤 CXEndCallAction 이 아직 미완료(isComplete == NO)면
//   [action fulfill] 을 1회 호출해 CallKit 화면이 '통화 실패' 타임아웃까지 남지 않게 한다(테스트 전용).
//   CallKit 프레임워크를 링크하지 않는다 — isComplete/fulfill 모두 respondsToSelector + 런타임 호출.
@protocol VNCallKitActionProto <NSObject>
- (BOOL)isComplete;
- (void)fulfill;
@end

static char kVNEndCallScheduledKey;

static void VNCallKitEndFallbackFulfill(id action) {
    @try {
        id<VNCallKitActionProto> a = (id<VNCallKitActionProto>)action;
        if ([a respondsToSelector:@selector(isComplete)] && [a isComplete]) return;
        if ([a respondsToSelector:@selector(fulfill)]) {
            [a fulfill];
            NSLog(@"[Undo] CallKit end fallback fulfill fired");
        }
    } @catch (NSException *ex) {
        (void)ex;
    }
}

static void VNCallKitPerformEndCallAction(id self, SEL _cmd, id provider, id action) {
    IMP orig = VNOrigFor(self, _cmd);
    if (orig) ((void (*)(id, SEL, id, id))orig)(self, _cmd, provider, action);
    if (!action) return;
    @try {
        if (objc_getAssociatedObject(action, &kVNEndCallScheduledKey)) return;   // 같은 action 중복 예약 금지
        objc_setAssociatedObject(action, &kVNEndCallScheduledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } @catch (NSException *ex) {
        return;
    }
    __weak id weakAction = action;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        id a = weakAction;
        if (a) VNCallKitEndFallbackFulfill(a);
    });
}

static int VNInstallCallKitTestHook(void) {
    Class cls = objc_getClass("_TtC9VoiceTalk16VTCallKitManager");
    if (!cls) return 0;
    SEL sel = NSSelectorFromString(@"provider:performEndCallAction:");
    if (!class_getInstanceMethod(cls, sel)) return 0;
    VNHookMethod(cls, sel, (IMP)VNCallKitPerformEndCallAction);
    return 1;
}

// (v6) v3~v5 에서 탭 공백(채팅 탭 상단 · 오픈채팅 탭 위/아래 · 더보기 중간)을 줄이려고
// 넣었던 추측성 뷰 접기 훅(비즈보드 셀 8종 hidden/height 제약, ChatListViewController
// bizboardController.heightConstraint, MoreTab 광고 컨테이너 접기, OpenChatBizBoardView
// 접기, 광고 셀 preferredLayoutAttributesFittingAttributes 등)은 실기기에서 효과가
// 없었고 실제 높이를 정하는 지점(테이블 delegate 높이 반환 / Swift 레이아웃)도 아니어서
// 모두 제거했다. 남은 훅은 클래스·메서드·오프셋이 메타데이터/디스어셈블리로 확인된
// 것(광고 로더 차단, SQL 투영, 복호화 배지, 미디어 배지, 흔들기 메뉴)만 건다.

#pragma mark - 2) 삭제된 메시지 읽기 투영 (SQLite GOT 리바인딩)

// 카카오톡은 시스템 libsqlite3 가 아니라 번들 SQLCipher 를 쓴다.
//   · 앱 본문  → Frameworks/SQLCipher.framework/SQLCipher
//   · GRDB     → Frameworks/GRDBSQLCipher.framework/GRDBSQLCipher
// 따라서 "진짜 함수" 주소는 각 라이브러리 핸들에서 dlsym 으로 얻고,
// 그 주소와 일치하는 GOT 슬롯만 우리 함수로 바꾼다(라이브러리별 lane).
typedef struct sqlite3 sqlite3;
typedef struct sqlite3_stmt sqlite3_stmt;

typedef struct {
    void *handle;
    const char *libName;
    int (*prepare)(sqlite3 *, const char *, int, sqlite3_stmt **, const char **);
    int (*prepare_v2)(sqlite3 *, const char *, int, sqlite3_stmt **, const char **);
    int (*prepare_v3)(sqlite3 *, const char *, int, unsigned int, sqlite3_stmt **, const char **);
    int (*bind_int64)(sqlite3_stmt *, int, long long);
    int (*bind_text)(sqlite3_stmt *, int, const char *, int, void (*)(void *));   // (v14) WRITE bind 진단용
    long long (*column_int64)(sqlite3_stmt *, int);
    const char *(*sql)(sqlite3_stmt *);
    const char *(*column_name)(sqlite3_stmt *, int);
    const char *(*column_text)(sqlite3_stmt *, int);
    int (*column_bytes)(sqlite3_stmt *, int);
    int (*column_count)(sqlite3_stmt *);
    // (v15) UPDATE 훅: 같은 db 핸들에서 원본 prepare_v2 로 SELECT 조회용
    sqlite3 *(*db_handle)(sqlite3_stmt *);
    int (*step)(sqlite3_stmt *);
    int (*finalize)(sqlite3_stmt *);
} vn_lane;

static vn_lane vnLaneGRDB;
static vn_lane vnLaneMain;

static BOOL vnProjectionEnabled = YES;
static BOOL vnBadgeEnabled = YES;      // (v4) vanish.deleted.badge — 삭제된 텍스트 메시지 앞에 "[삭제됨] "
static int vnPrepareRewrites = 0;
static int vnPrepareLogs = 0;
static int vnColumnMasked = 0;
static int vnBindNeutralized = 0;
static int vnTypePredicateRewrites = 0;
static int vnTypePredicateLogs = 0;
static int vnUpdMediaLogs = 0;          // (v15) UPDATE 로 등록한 삭제 미디어 로그 최대 20회
static int vnUpdLookupFailLogs = 0;     // (v15) UPDATE id 조회 실패 로그 최대 4회
static int vnBadgeApplied = 0;
static int vnBadgeCaptured = 0;
static int vnReboundSlots = 0;
static BOOL vnLaneGRDBReady = NO;
static BOOL vnLaneMainReady = NO;

static int vn_lc(int c) { return (c >= 'A' && c <= 'Z') ? (c + 32) : c; }

static BOOL vn_memmem(const char *hay, size_t hn, const char *needle, size_t nn) {
    if (nn == 0 || hn < nn) return NO;
    for (size_t i = 0; i + nn <= hn; i++) {
        if (hay[i] == needle[0] && memcmp(hay + i, needle, nn) == 0) return YES;
    }
    return NO;
}

static BOOL vn_has_ci(const char *s, size_t n, const char *lower) {
    size_t m = strlen(lower);
    if (n < m) return NO;
    for (size_t i = 0; i + m <= n; i++) {
        size_t k = 0;
        while (k < m && vn_lc((unsigned char)s[i + k]) == lower[k]) k++;
        if (k == m) return YES;
    }
    return NO;
}

static BOOL vn_sql_is_select(const char *s, size_t n) {
    size_t i = 0;
    while (i < n && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r' ||
                     s[i] == '(')) i++;
    if (i + 6 <= n) {
        static const char *sel = "select";
        size_t k = 0;
        while (k < 6 && vn_lc((unsigned char)s[i + k]) == sel[k]) k++;
        if (k == 6) return YES;
    }
    if (i + 4 <= n) {
        static const char *wit = "with";
        size_t k = 0;
        while (k < 4 && vn_lc((unsigned char)s[i + k]) == wit[k]) k++;
        if (k == 4) return YES;
    }
    return NO;
}

// 메시지 테이블을 읽는 SELECT 인지 (SELECT/WITH 로 시작 + 본문에 message 테이블)
static BOOL vn_sql_is_message_read_n(const char *sql, size_t n) {
    if (!sql || n == 0) return NO;
    if (!vn_sql_is_select(sql, n)) return NO;
    return vn_has_ci(sql, n, "message");
}

static BOOL vn_sql_is_message_read(const char *sql) {
    if (!sql) return NO;
    return vn_sql_is_message_read_n(sql, strlen(sql));
}

#define VN_DELETED_MASK_TEXT "16384"

// SELECT 안의  "type & 16384"  →  "type & 0"  로 바꾼다.
//   · 앞 글자가 식별자 문자면 건너뛴다(type2, subtype 등 보호)
//   · & 와 숫자 사이 공백/줄바꿈은 몇 개든 허용
//   · 반환값은 malloc 한 새 문자열(호출자가 free). 바뀐 게 없으면 NULL.
static char *vn_rewrite_delete_mask(const char *zSql, int nByte, int *outLen) {
    if (!zSql) return NULL;
    size_t n = (nByte >= 0) ? (size_t)nByte : strlen(zSql);
    if (n == 0 || n > (1u << 20)) return NULL;   // 비정상적으로 긴 SQL 은 건드리지 않는다

    size_t hits[8];
    int count = 0;
    for (size_t i = 0; i + 4 <= n && count < 8; i++) {
        if (vn_lc((unsigned char)zSql[i]) != 't') continue;
        if (vn_lc((unsigned char)zSql[i + 1]) != 'y') continue;
        if (vn_lc((unsigned char)zSql[i + 2]) != 'p') continue;
        if (vn_lc((unsigned char)zSql[i + 3]) != 'e') continue;
        if (i > 0) {
            unsigned char p = (unsigned char)zSql[i - 1];
            if (isalnum(p) || p == '_') continue;
        }
        size_t j = i + 4;
        while (j < n && isspace((unsigned char)zSql[j])) j++;
        if (j >= n || zSql[j] != '&') continue;
        j++;
        while (j < n && isspace((unsigned char)zSql[j])) j++;
        size_t d0 = j;
        while (j < n && zSql[j] >= '0' && zSql[j] <= '9') j++;
        if (j - d0 != 5) continue;
        if (memcmp(zSql + d0, VN_DELETED_MASK_TEXT, 5) != 0) continue;
        if (j < n && zSql[j] >= '0' && zSql[j] <= '9') continue;
        hits[count++] = d0;
        i = j - 1;
    }
    if (count == 0) return NULL;

    size_t newLen = n - (size_t)count * 4;   // "16384" → "0"
    char *out = (char *)malloc(newLen + 1);
    if (!out) return NULL;
    size_t src = 0, dst = 0;
    for (int k = 0; k < count; k++) {
        size_t h = hits[k];
        size_t chunk = h - src;
        memcpy(out + dst, zSql + src, chunk);
        dst += chunk;
        out[dst++] = '0';
        src = h + 5;
    }
    size_t rest = n - src;
    memcpy(out + dst, zSql + src, rest);
    dst += rest;
    out[dst] = '\0';
    if (outLen) *outLen = (int)dst;
    return out;
}

// ─────────────────────────────────────────────────────────────────────────
// (v4) 삭제 메시지의 미디어 뷰어 진입 차단 원인: 갤러리/미디어 목록 조회의
//      `type IN (2, 3, 28, 27)` 같은 타입 목록 필터는 SQL WHERE 단계에서
//      삭제 비트(0x4000) 붙은 행(type=16386/16387/…)을 제외한다.
//      (칼럼 읽기 마스크는 SELECT 결과 값에만 적용되어 WHERE 평가에는 소용없다.)
//      그래서 메시지 SELECT 안의 type 비교식에도 0x4000 제거 마스크를 씌운다.
//        type IN (2, 3, 28, 27)   →  (type & 16383) IN (2, 3, 28, 27)
//        type = 2                 →  (type & 16383) = 2
//        "Message"."type" IN (…)  →  ("Message"."type" & 16383) IN (…)
//   · 식별자 경계(type2, subtype, feedType …)·문자열 리터럴·주석은 건드리지 않는다.
//   · IN 목록에 16384 이상 숫자나 서브쿼리/식별자가 있으면 건드리지 않는다
//     (삭제 행만 골라내는 식을 망가뜨리지 않기 위해).
//   · = / == 뒤 값이 16384 이상 숫자면 건드리지 않는다.
// 반환: malloc 한 새 문자열(호출자가 free). 바뀐 게 없으면 NULL.
static BOOL vn_type_in_list_ok(const char *s, size_t n, size_t pos) {
    // pos = '(' 위치. 목록이 단순 리터럴(?, 16384 미만 숫자, null, 문자열)뿐이면 YES.
    size_t k = pos + 1;
    int depth = 1;
    size_t limit = (k + 400 < n) ? k + 400 : n;
    while (k < limit && depth > 0) {
        char c = s[k];
        if (c == '\'') {
            k++;
            while (k < n) {
                if (s[k] == '\'') {
                    if (k + 1 < n && s[k + 1] == '\'') { k += 2; continue; }
                    k++;
                    break;
                }
                k++;
            }
            continue;
        }
        if (c == '(') { depth++; k++; continue; }
        if (c == ')') { depth--; k++; continue; }
        if (c == '?') { k++; continue; }
        if (c >= '0' && c <= '9') {
            size_t d0 = k;
            long long v = 0;
            while (k < n && s[k] >= '0' && s[k] <= '9' && v < 1000000000LL) {
                v = v * 10 + (s[k] - '0');
                k++;
            }
            if (k - d0 > 9 || v >= 0x4000) return NO;
            continue;
        }
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_') {
            size_t st = k;
            while (k < n) {
                char d = s[k];
                if ((d >= 'A' && d <= 'Z') || (d >= 'a' && d <= 'z') ||
                    (d >= '0' && d <= '9') || d == '_' || d == '$') k++;
                else break;
            }
            if (k - st == 4 && vn_lc((unsigned char)s[st]) == 'n' && vn_lc((unsigned char)s[st + 1]) == 'u' &&
                vn_lc((unsigned char)s[st + 2]) == 'l' && vn_lc((unsigned char)s[st + 3]) == 'l') continue;
            return NO;   // 서브쿼리(select)·식별자 → 식을 보존
        }
        if (c == '-' && k + 1 < n && s[k + 1] >= '0' && s[k + 1] <= '9') return NO;
        k++;
    }
    return (depth == 0) ? YES : NO;
}

static char *vn_rewrite_type_predicates(const char *zSql, int nByte, int *outLen) {
    if (!zSql) return NULL;
    size_t n = (nByte >= 0) ? (size_t)nByte : strlen(zSql);
    if (n == 0 || n > (1u << 20)) return NULL;
    if (!vn_sql_is_select(zSql, n)) return NULL;   // SELECT/WITH 에서만

    size_t ins[64], closeAt[64];
    int count = 0;
    size_t i = 0;
    while (i < n && count < 64) {
        char c = zSql[i];
        if (c == '\'') {                          // 문자열 리터럴 건너뛰기
            i++;
            while (i < n) {
                if (zSql[i] == '\'') {
                    if (i + 1 < n && zSql[i + 1] == '\'') { i += 2; continue; }
                    i++;
                    break;
                }
                i++;
            }
            continue;
        }
        if (c == '-' && i + 1 < n && zSql[i + 1] == '-') {   // -- 주석
            while (i < n && zSql[i] != '\n') i++;
            continue;
        }
        if (c == '/' && i + 1 < n && zSql[i + 1] == '*') {   // /* */ 주석
            i += 2;
            while (i + 1 < n && !(zSql[i] == '*' && zSql[i + 1] == '/')) i++;
            i = (i + 1 < n) ? i + 2 : n;
            continue;
        }
        size_t ts = 0, te = 0;
        if (c == '"' || c == '`' || c == '[') {              // 따옴표 식별자 "type" `type` [type]
            char qc = (c == '[') ? ']' : c;
            size_t k = i + 1;
            while (k < n && zSql[k] != qc) k++;
            if (k < n && (k - (i + 1)) == 4 &&
                vn_lc((unsigned char)zSql[i + 1]) == 't' && vn_lc((unsigned char)zSql[i + 2]) == 'y' &&
                vn_lc((unsigned char)zSql[i + 3]) == 'p' && vn_lc((unsigned char)zSql[i + 4]) == 'e') {
                ts = i; te = k + 1;
            } else {
                i = (k < n) ? k + 1 : n;
                continue;
            }
        } else if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_') {
            if (i > 0) {
                unsigned char p = (unsigned char)zSql[i - 1];
                if (isalnum(p) || p == '_' || p == '$') { i++; continue; }
            }
            size_t k = i;
            while (k < n) {
                char d = zSql[k];
                if ((d >= 'A' && d <= 'Z') || (d >= 'a' && d <= 'z') ||
                    (d >= '0' && d <= '9') || d == '_' || d == '$') k++;
                else break;
            }
            ts = i; te = k;
            if (te - ts != 4 || vn_lc((unsigned char)zSql[ts]) != 't' ||
                vn_lc((unsigned char)zSql[ts + 1]) != 'y' ||
                vn_lc((unsigned char)zSql[ts + 2]) != 'p' ||
                vn_lc((unsigned char)zSql[ts + 3]) != 'e') {
                i = te;
                continue;
            }
        } else {
            i++;
            continue;
        }

        // 연산자: IN / NOT IN / = / ==
        size_t j = te;
        while (j < n && isspace((unsigned char)zSql[j])) j++;
        BOOL ok = NO;
        if (j + 1 < n && vn_lc((unsigned char)zSql[j]) == 'i' && vn_lc((unsigned char)zSql[j + 1]) == 'n') {
            size_t k = j + 2;
            if (k >= n || !(isalnum((unsigned char)zSql[k]) || zSql[k] == '_')) {
                while (k < n && isspace((unsigned char)zSql[k])) k++;
                if (k < n && zSql[k] == '(' && vn_type_in_list_ok(zSql, n, k)) ok = YES;
            }
        } else if (j + 3 < n && vn_lc((unsigned char)zSql[j]) == 'n' && vn_lc((unsigned char)zSql[j + 1]) == 'o' &&
                   vn_lc((unsigned char)zSql[j + 2]) == 't' && isspace((unsigned char)zSql[j + 3])) {
            size_t k = j + 3;
            while (k < n && isspace((unsigned char)zSql[k])) k++;
            if (k + 1 < n && vn_lc((unsigned char)zSql[k]) == 'i' && vn_lc((unsigned char)zSql[k + 1]) == 'n' &&
                (k + 2 >= n || !(isalnum((unsigned char)zSql[k + 2]) || zSql[k + 2] == '_'))) {
                size_t m = k + 2;
                while (m < n && isspace((unsigned char)zSql[m])) m++;
                if (m < n && zSql[m] == '(' && vn_type_in_list_ok(zSql, n, m)) ok = YES;
            }
        } else if (j < n && zSql[j] == '=') {
            size_t k = j + 1;
            if (k < n && zSql[k] == '=') k++;
            while (k < n && isspace((unsigned char)zSql[k])) k++;
            if (k < n && zSql[k] == '?') {
                ok = YES;
            } else if (k < n && zSql[k] >= '0' && zSql[k] <= '9') {
                size_t d0 = k;
                long long v = 0;
                while (k < n && zSql[k] >= '0' && zSql[k] <= '9' && v < 1000000000LL) {
                    v = v * 10 + (zSql[k] - '0');
                    k++;
                }
                if (k - d0 <= 9 && v < 0x4000) ok = YES;   // 삭제 값 직접 조회는 보존
            }
        }
        if (!ok) { i = te; continue; }

        // 한정자("Message".type / m.type)가 있으면 그 앞부터 감싼다.
        size_t wrapStart = ts, back = ts;
        while (back > 0) {
            size_t q = back;
            while (q > 0 && isspace((unsigned char)zSql[q - 1])) q--;
            if (q == 0 || zSql[q - 1] != '.') break;
            q--;
            while (q > 0 && isspace((unsigned char)zSql[q - 1])) q--;
            size_t e = q;
            if (e == 0) break;
            char last = zSql[e - 1];
            if (last == '"' || last == '`') {
                char qc = last;
                e--;
                while (e > 0 && zSql[e - 1] != qc) e--;
                if (e > 0) e--;
            } else if (last == ']') {
                while (e > 0 && zSql[e - 1] != '[') e--;
                if (e > 0) e--;
            } else {
                while (e > 0) {
                    char d = zSql[e - 1];
                    if ((d >= 'A' && d <= 'Z') || (d >= 'a' && d <= 'z') ||
                        (d >= '0' && d <= '9') || d == '_' || d == '$') e--;
                    else break;
                }
            }
            if (e == q) break;
            wrapStart = e;
            back = e;
        }
        if (count > 0 && wrapStart <= closeAt[count - 1]) { i = te; continue; }
        ins[count] = wrapStart;
        closeAt[count] = te;
        count++;
        i = te;
    }
    if (count == 0) return NULL;

    size_t newLen = n + (size_t)count * 10;   // "(" + " & 16383)"
    char *out = (char *)malloc(newLen + 1);
    if (!out) return NULL;
    size_t src = 0, dst = 0;
    for (int k = 0; k < count; k++) {
        size_t a = ins[k], b = closeAt[k];
        size_t chunk = a - src;
        memcpy(out + dst, zSql + src, chunk);
        dst += chunk;
        out[dst++] = '(';
        chunk = b - a;
        memcpy(out + dst, zSql + a, chunk);
        dst += chunk;
        memcpy(out + dst, " & 16383)", 9);
        dst += 9;
        src = b;
    }
    size_t rest = n - src;
    memcpy(out + dst, zSql + src, rest);
    dst += rest;
    out[dst] = '\0';
    if (outLen) *outLen = (int)dst;
    return out;
}

// "type & ?" 형태로 마스크가 바인드되는 경우, 그 ? 의 파라미터 번호(1부터)를 돌려준다.
static int vn_mask_param_index(const char *sql) {
    if (!sql) return 0;
    size_t n = strlen(sql);
    for (size_t i = 0; i + 4 <= n; i++) {
        if (vn_lc((unsigned char)sql[i]) == 't' && vn_lc((unsigned char)sql[i + 1]) == 'y' &&
            vn_lc((unsigned char)sql[i + 2]) == 'p' && vn_lc((unsigned char)sql[i + 3]) == 'e') {
            if (i > 0) {
                unsigned char p = (unsigned char)sql[i - 1];
                if (isalnum(p) || p == '_') continue;
            }
            size_t j = i + 4;
            while (j < n && isspace((unsigned char)sql[j])) j++;
            if (j >= n || sql[j] != '&') continue;
            j++;
            while (j < n && isspace((unsigned char)sql[j])) j++;
            if (j >= n || sql[j] != '?') continue;
            int idx = 0;
            BOOL inStr = NO;
            char quote = 0;
            for (size_t k = 0; k < j; k++) {
                char c = sql[k];
                if (inStr) {
                    if (c == quote) inStr = NO;
                } else if (c == '\'' || c == '"') {
                    inStr = YES; quote = c;
                } else if (c == '?') {
                    idx++;
                }
            }
            return idx + 1;
        }
    }
    return 0;
}

static const char *vn_stmt_sql(vn_lane *L, sqlite3_stmt *stmt) {
    if (!stmt || !L || !L->sql) return NULL;
    return L->sql(stmt);
}

// (v17) v14~v16 의 WRITE seen/bind/text/field 진단 로그는 제거했다(기능 훅만 유지).

// ─────────────────────────────────────────────────────────────────────────
// (v15) UPDATE "Message"/"OpenChatMessage" 훅
//   내가 '모두에게서 삭제'할 때 앱은 SELECT 없이 UPDATE "Message" SET "type"=? ... 를 직접 실행해
//   vn_capture_deleted_media(읽기 경로)가 안 돈다. prepare 성공 후 SQL 의 SET/WHERE ? 파라미터 번호를
//   파싱해 64칸 슬롯 링에 저장하고, bind_int64 시 type 에 0x4000(삭제 비트)이 오면(기본 타입 1 제외)
//   chatId/serverLogId 를 모아 vn_media_add 로 등록한다.
//   · logIdx 가 없고 idIdx(WHERE "ID"=?)만 있으면 같은 db 핸들의 원본 prepare_v2 로
//     SELECT chatId, serverLogId FROM Message/OpenChatMessage WHERE ID=? 를 조회한다(thread-local 재진입 가드).
//   · 등록 후 메인큐에서 보이는 채팅방 BubbleCell 들의 VNMediaBadgeUpdate 를 다음 프레임에 재실행한다.
#define VN_UPD_RING 64

typedef struct {
    sqlite3_stmt *stmt;
    int valid;
    int kind;                       // 0 = Message, 1 = OpenChatMessage
    int typeIdx, chatIdx, logIdx, idIdx;
    int hit, fired;
    long long chat, log, rowId;
} vn_upd_entry;

static vn_upd_entry vnUpdRing[VN_UPD_RING];
static int vnUpdNext = 0;
static int vnUpdArmed = 0;
static pthread_mutex_t vnUpdLock = PTHREAD_MUTEX_INITIALIZER;

static void vn_media_add(long long chat, long long log, int kind);   // 아래(v6 미디어 레지스트리)에서 정의
static void vn_persist_deleted_id(long long chat, long long log);   // 아래(v17 영구 저장소)에서 정의
static void VNMediaBadgeUpdate(UITableViewCell *cell);              // 아래(v6 배지)에서 정의

static BOOL vn_sql_ident_char(char c) {
    return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
           (c >= '0' && c <= '9') || c == '_' || c == '$';
}

static size_t vn_sql_skip_squote(const char *s, size_t n, size_t i) {
    // s[i] == '\''
    i++;
    while (i < n) {
        if (s[i] == '\'') {
            if (i + 1 < n && s[i + 1] == '\'') { i += 2; continue; }
            return i + 1;
        }
        i++;
    }
    return i;
}

static BOOL vn_sql_word_eq(const char *w, size_t wl, const char *lower) {
    size_t m = strlen(lower);
    if (wl != m) return NO;
    for (size_t i = 0; i < m; i++) {
        if (vn_lc((unsigned char)w[i]) != lower[i]) return NO;
    }
    return YES;
}

// UPDATE [OR <conflict>] [schema.]table SET ... [WHERE ...] 에서
// table 이 Message/OpenChatMessage 이고 SET 에 type=? 이 있으면 파라미터 번호를 돌려준다.
static BOOL vn_parse_update_message(const char *sql, size_t n, int *outKind,
                                    int *outTypeIdx, int *outChatIdx,
                                    int *outLogIdx, int *outIdIdx) {
    if (!sql || n < 10 || n > (1u << 20)) return NO;
    size_t i = 0;
    while (i < n && isspace((unsigned char)sql[i])) i++;
    if (i + 6 > n || !vn_sql_word_eq(sql + i, 6, "update")) return NO;
    i += 6;
    if (i < n && vn_sql_ident_char(sql[i])) return NO;
    while (i < n && isspace((unsigned char)sql[i])) i++;
    // OR ABORT | OR ROLLBACK | OR FAIL | OR IGNORE | OR REPLACE (선택)
    if (i + 2 <= n && vn_sql_word_eq(sql + i, 2, "or") &&
        !(i + 2 < n && vn_sql_ident_char(sql[i + 2]))) {
        size_t j = i + 2;
        while (j < n && isspace((unsigned char)sql[j])) j++;
        size_t w0 = j;
        while (j < n && vn_sql_ident_char(sql[j])) j++;
        if (j > w0) i = j;
        while (i < n && isspace((unsigned char)sql[i])) i++;
    }
    // 테이블 이름: [schema.]table (따옴표 가능)
    int kind = -1;
    for (int part = 0; part < 2; part++) {
        if (i >= n) return NO;
        char tname[128];
        size_t tl = 0;
        if (sql[i] == '"') {
            size_t j = i + 1;
            while (j < n) {
                if (sql[j] == '"') {
                    if (j + 1 < n && sql[j + 1] == '"') {
                        if (tl < sizeof(tname) - 1) tname[tl++] = '"';
                        j += 2; continue;
                    }
                    break;
                }
                if (tl < sizeof(tname) - 1) tname[tl++] = sql[j];
                j++;
            }
            if (j >= n) return NO;
            i = j + 1;
        } else {
            size_t j = i;
            while (j < n && vn_sql_ident_char(sql[j])) {
                if (tl < sizeof(tname) - 1) tname[tl++] = sql[j];
                j++;
            }
            if (j == i) return NO;
            i = j;
        }
        tname[tl] = '\0';
        if (vn_sql_word_eq(tname, tl, "message")) kind = 0;
        else if (vn_sql_word_eq(tname, tl, "openchatmessage")) kind = 1;
        else kind = -1;
        while (i < n && isspace((unsigned char)sql[i])) i++;
        if (i < n && sql[i] == '.') {            // schema.table
            i++;
            while (i < n && isspace((unsigned char)sql[i])) i++;
            continue;
        }
        break;
    }
    if (kind < 0) return NO;

    int sec = 0;              // 0 = 머리, 1 = SET, 2 = WHERE, 3 = 기타(중단)
    int paramNo = 0;
    int typeIdx = 0, chatIdx = 0, logIdx = 0, idIdx = 0;

    while (i < n) {
        char c = sql[i];
        if (isspace((unsigned char)c)) { i++; continue; }
        if (c == '\'') { i = vn_sql_skip_squote(sql, n, i); continue; }
        if (c == '?') { paramNo++; i++; continue; }

        size_t tokStart = 0, tokLen = 0;
        BOOL quoted = NO;
        if (c == '"') {
            size_t j = i + 1;
            tokStart = j;
            while (j < n) {
                if (sql[j] == '"') {
                    if (j + 1 < n && sql[j + 1] == '"') { j += 2; continue; }
                    break;
                }
                j++;
            }
            if (j >= n) break;
            tokLen = j - tokStart;
            quoted = YES;
            i = j + 1;
        } else if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_') {
            size_t j = i;
            while (j < n && vn_sql_ident_char(sql[j])) j++;
            tokStart = i; tokLen = j - i;
            i = j;
        } else {
            i++;
            continue;
        }

        // 키워드(SET / WHERE) — 따옴표 없는 bare word 일 때만
        if (!quoted) {
            if (sec == 0 && vn_sql_word_eq(sql + tokStart, tokLen, "set")) { sec = 1; continue; }
            if (sec != 2 && (sec == 1 || sec == 0) && vn_sql_word_eq(sql + tokStart, tokLen, "where")) {
                sec = 2; continue;
            }
            if (sec == 2 && (vn_sql_word_eq(sql + tokStart, tokLen, "returning") ||
                             vn_sql_word_eq(sql + tokStart, tokLen, "limit"))) {
                sec = 3; continue;
            }
        }

        // 할당 패턴: <identifier> [ws] '=' [ws] '?'  ('==' 제외)
        if (sec == 1 || sec == 2) {
            size_t j = i;
            while (j < n && isspace((unsigned char)sql[j])) j++;
            if (j < n && sql[j] == '=' && !(j + 1 < n && sql[j + 1] == '=')) {
                j++;
                while (j < n && isspace((unsigned char)sql[j])) j++;
                if (j < n && sql[j] == '?') {
                    paramNo++;
                    int pno = paramNo;
                    if (sec == 1) {
                        if (vn_sql_word_eq(sql + tokStart, tokLen, "type") && typeIdx == 0) typeIdx = pno;
                    } else if (vn_sql_word_eq(sql + tokStart, tokLen, "id") && idIdx == 0) {
                        idIdx = pno;
                    }
                    // chatId / serverLogId 는 SET·WHERE 어느 쪽에 와도 받는다.
                    if (vn_sql_word_eq(sql + tokStart, tokLen, "chatid") && chatIdx == 0) chatIdx = pno;
                    else if (vn_sql_word_eq(sql + tokStart, tokLen, "serverlogid") && logIdx == 0) logIdx = pno;
                    i = j + 1;
                    continue;
                }
            }
        }
    }
    if (typeIdx == 0) return NO;
    if (outKind) *outKind = kind;
    if (outTypeIdx) *outTypeIdx = typeIdx;
    if (outChatIdx) *outChatIdx = chatIdx;
    if (outLogIdx) *outLogIdx = logIdx;
    if (outIdIdx) *outIdIdx = idIdx;
    return YES;
}

static void vn_upd_store_stmt(sqlite3_stmt *stmt, int kind, int typeIdx, int chatIdx,
                              int logIdx, int idIdx) {
    if (!stmt) return;
    pthread_mutex_lock(&vnUpdLock);
    int slot = -1;
    for (int i = 0; i < VN_UPD_RING; i++) {
        if (vnUpdRing[i].valid && vnUpdRing[i].stmt == stmt) { slot = i; break; }
    }
    if (slot < 0) {
        for (int i = 0; i < VN_UPD_RING; i++) {
            if (!vnUpdRing[i].valid) { slot = i; break; }
        }
    }
    if (slot < 0) {
        slot = vnUpdNext;
        vnUpdNext = (vnUpdNext + 1) % VN_UPD_RING;
    }
    if (!vnUpdRing[slot].valid) __atomic_add_fetch(&vnUpdArmed, 1, __ATOMIC_RELAXED);
    vn_upd_entry *e = &vnUpdRing[slot];
    memset(e, 0, sizeof(*e));
    e->stmt = stmt;
    e->valid = 1;
    e->kind = kind;
    e->typeIdx = typeIdx;
    e->chatIdx = chatIdx;
    e->logIdx = logIdx;
    e->idIdx = idIdx;
    pthread_mutex_unlock(&vnUpdLock);
}

static void vn_upd_clear_stmt(sqlite3_stmt *stmt) {
    if (!stmt) return;
    if (__atomic_load_n(&vnUpdArmed, __ATOMIC_RELAXED) <= 0) return;
    pthread_mutex_lock(&vnUpdLock);
    for (int i = 0; i < VN_UPD_RING; i++) {
        if (vnUpdRing[i].valid && vnUpdRing[i].stmt == stmt) {
            memset(&vnUpdRing[i], 0, sizeof(vnUpdRing[i]));
            __atomic_sub_fetch(&vnUpdArmed, 1, __ATOMIC_RELAXED);
        }
    }
    pthread_mutex_unlock(&vnUpdLock);
}

// (v15) logIdx 가 없고 WHERE ID=? 만 있을 때: 같은 db 핸들의 원본 prepare_v2 로
//   SELECT chatId, serverLogId FROM Message/OpenChatMessage WHERE ID=? 조회 (재진입 가드)
static __thread int vnUpdLookupBusy = 0;

static void vn_upd_lookup_media(vn_lane *L, sqlite3_stmt *stmt, long long rowId, int kind) {
    if (!L || !stmt || rowId == 0 || kind < 0 || kind > 1) return;
    if (vnUpdLookupBusy) return;
    if (!L->db_handle || !L->step || !L->finalize) return;
    sqlite3 *db = L->db_handle(stmt);
    if (!db) return;
    vnUpdLookupBusy = 1;
    const char *q = kind ? "SELECT chatId, serverLogId FROM OpenChatMessage WHERE ID=?"
                         : "SELECT chatId, serverLogId FROM Message WHERE ID=?";
    sqlite3_stmt *sel = NULL;
    int rc = -1;
    if (L->prepare_v2) rc = L->prepare_v2(db, q, -1, &sel, NULL);
    else if (L->prepare_v3) rc = L->prepare_v3(db, q, -1, 0, &sel, NULL);
    if (rc == 0 && sel) {
        if (L->bind_int64) L->bind_int64(sel, 1, rowId);
        int src = L->step(sel);
        if (src == 100) {   // SQLITE_ROW
            long long chat = L->column_int64 ? L->column_int64(sel, 0) : 0;
            long long log = L->column_int64 ? L->column_int64(sel, 1) : 0;
            if (log > 0) {
                vn_persist_deleted_id(chat, log);
                int k = __atomic_fetch_add(&vnUpdMediaLogs, 1, __ATOMIC_RELAXED);
                if (k < 20) VNLog(@"[Vanish][SQL] UPDATE deleted media registered (kind %d, chat %lld, log %lld)", kind, chat, log);
            } else {
                int k = __atomic_fetch_add(&vnUpdLookupFailLogs, 1, __ATOMIC_RELAXED);
                if (k < 4) VNLog(@"[Vanish][SQL] UPDATE media lookup empty (kind %d, rowId %lld, log %lld)", kind, rowId, log);
            }
        } else {
            int k = __atomic_fetch_add(&vnUpdLookupFailLogs, 1, __ATOMIC_RELAXED);
            if (k < 4) VNLog(@"[Vanish][SQL] UPDATE media lookup step rc %d (kind %d, rowId %lld)", src, kind, rowId);
        }
        L->finalize(sel);
    } else {
        int k = __atomic_fetch_add(&vnUpdLookupFailLogs, 1, __ATOMIC_RELAXED);
        if (k < 4) VNLog(@"[Vanish][SQL] UPDATE media lookup prepare rc %d (kind %d, rowId %lld)", rc, kind, rowId);
    }
    vnUpdLookupBusy = 0;
}

// (v15) 보이는 채팅방 테이블뷰에서 ChatBubble 셀만 VNMediaBadgeUpdate 재실행
static UITableView *vn_find_chat_tableview(UIView *root) {
    if (!root) return nil;
    UIView *queue[256];
    int tail = 0;
    queue[tail++] = root;
    UITableView *fallback = nil;
    for (int head = 0; head < tail && head < 256; head++) {
        UIView *v = queue[head];
        if ([v isKindOfClass:[UITableView class]]) {
            UITableView *t = (UITableView *)v;
            if (t.window != nil && t.visibleCells.count > 0) {
                id d = t.delegate;
                NSString *dn = d ? (NSStringFromClass([d class]) ?: @"") : @"";
                if ([dn containsString:@"ChattingTableViewController"]) return t;
                if (!fallback) fallback = t;
            }
        }
        NSArray<UIView *> *subs = v.subviews;
        NSUInteger n = subs.count;
        if (n > 32) n = 32;
        for (NSUInteger i = 0; i < n && tail < 256; i++) queue[tail++] = subs[i];
    }
    return fallback;
}

static void vn_badge_refresh_pass(void) {
    if (!vnBadgeEnabled) return;
    @try {
        NSMutableArray<UIWindow *> *wins = [NSMutableArray array];
        if (@available(iOS 13.0, *)) {
            for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
                if (![sc isKindOfClass:[UIWindowScene class]]) continue;
                for (UIWindow *w in ((UIWindowScene *)sc).windows) if (w) [wins addObject:w];
            }
        }
        if (wins.count == 0) {
            UIWindow *kw = [UIApplication sharedApplication].keyWindow;
            if (kw) [wins addObject:kw];
        }
        BOOL touched = NO;
        for (UIWindow *w in wins) {
            UITableView *tv = vn_find_chat_tableview(w);
            if (!tv) continue;
            for (UITableViewCell *cell in tv.visibleCells) {
                NSString *cn = NSStringFromClass([cell class]) ?: @"";
                if (!([cn containsString:@"ChatBubble"] || [cn containsString:@"BubbleCell"])) continue;
                VNMediaBadgeUpdate(cell);
                touched = YES;
            }
        }
        if (touched) VNLog(@"[Vanish][badge] refresh pass after UPDATE");
    } @catch (NSException *e) { }
}

static int vnUpdRefreshPending = 0;

static void vn_trigger_badge_refresh(void) {
    if (!vnBadgeEnabled) return;
    if (__atomic_exchange_n(&vnUpdRefreshPending, 1, __ATOMIC_ACQ_REL)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        __atomic_store_n(&vnUpdRefreshPending, 0, __ATOMIC_RELEASE);
        vn_badge_refresh_pass();
        // 다음 프레임에도 한 번 더 (셀 재사용·레이아웃 반영 후)
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            vn_badge_refresh_pass();
        });
    });
}

// kind: 0 = sqlite3_prepare, 1 = sqlite3_prepare_v2, 2 = sqlite3_prepare_v3
static int vn_prepare_impl(vn_lane *L, int kind, sqlite3 *db, const char *zSql, int nByte,
                           unsigned int flags, sqlite3_stmt **ppStmt, const char **pzTail) {
    char *tmp = NULL;
    char *tmpType = NULL;
    int newLen = 0;
    int typeLen = 0;
    const char *use = zSql;
    int useLen = nByte;

    if (zSql && vnProjectionEnabled) {
        size_t n = (nByte >= 0) ? (size_t)nByte : strlen(zSql);
        // 빠른 사전 필터: delete mask 문자열이 없으면 아무 것도 하지 않는다.
        if (n > 0 && n < (1u << 20) && vn_memmem(zSql, n, VN_DELETED_MASK_TEXT, 5) &&
            vn_sql_is_message_read(zSql)) {
            tmp = vn_rewrite_delete_mask(zSql, nByte, &newLen);
            if (tmp) {
                use = tmp;
                useLen = newLen;
                int k = __atomic_fetch_add(&vnPrepareRewrites, 1, __ATOMIC_RELAXED);
                if (k < 6) VNLog(@"[Vanish][SQL] delete-filter neutralized: %.160s", tmp);
            }
        }
        // (v4) 메시지 SELECT 의 type 목록/등가 필터에도 삭제 비트 제거 마스크 적용
        //      (갤러리·미디어 목록 조회가 삭제된 사진/동영상을 빼고 돌아가던 문제)
        {
            size_t un = (useLen >= 0) ? (size_t)useLen : strlen(use);
            if (un > 0 && un < (1u << 20) && vn_sql_is_message_read_n(use, un) &&
                vn_has_ci(use, un, "type")) {
                tmpType = vn_rewrite_type_predicates(use, useLen, &typeLen);
                if (tmpType) {
                    use = tmpType;
                    useLen = typeLen;
                    int k = __atomic_fetch_add(&vnTypePredicateRewrites, 1, __ATOMIC_RELAXED);
                    if (k < 6) VNLog(@"[Vanish][SQL] type-list filter neutralized: %.200s", tmpType);
                }
            }
        }
        // 진단: 메시지 SELECT 에 type & 가 있는데 우리 패턴과 달랐던 경우
        if (!tmp && n > 0 && n < (1u << 20) && __atomic_load_n(&vnPrepareLogs, __ATOMIC_RELAXED) < 4 &&
            vn_has_ci(zSql, n, "type &") && vn_sql_is_message_read(zSql)) {
            __atomic_fetch_add(&vnPrepareLogs, 1, __ATOMIC_RELAXED);
            VNLog(@"[Vanish][SQL] unrewritten type-filter: %.200s", zSql);
        }
        // 진단: type 목록 필터가 남은 채로 prepare 되는 메시지 SELECT (v4 확인용)
        if (!tmpType && n > 0 && n < (1u << 20) &&
            __atomic_load_n(&vnTypePredicateLogs, __ATOMIC_RELAXED) < 4 &&
            vn_has_ci(zSql, n, "type in") && vn_sql_is_message_read(zSql)) {
            __atomic_fetch_add(&vnTypePredicateLogs, 1, __ATOMIC_RELAXED);
            VNLog(@"[Vanish][SQL] unrewritten type-list: %.200s", zSql);
        }
    }

    int rc = 0;
    if (kind == 2 && L->prepare_v3) {
        rc = L->prepare_v3(db, use, useLen, flags, ppStmt, pzTail);
    } else if (kind == 0 && L->prepare) {
        rc = L->prepare(db, use, useLen, ppStmt, pzTail);
    } else if (L->prepare_v2) {
        rc = L->prepare_v2(db, use, useLen, ppStmt, pzTail);
    } else if (L->prepare_v3) {
        rc = L->prepare_v3(db, use, useLen, flags, ppStmt, pzTail);
    }

    if (tmp || tmpType) {
        // pzTail 은 호출자가 준 원본 버퍼를 가리켜야 한다(우리 버퍼는 곧 해제된다).
        if (pzTail && *pzTail) {
            size_t origLen = (nByte >= 0) ? (size_t)nByte : strlen(zSql);
            *pzTail = zSql + origLen;
        }
    }
    // (v17) v14~v16 의 WRITE seen/bind/text/field 진단 로그는 모두 끄고,
    //   UPDATE "Message"/"OpenChatMessage" 의 type 0x4000 감지 훅(기능)만 무음으로 유지한다.
    if (rc == 0 && ppStmt && *ppStmt && zSql) {
        size_t zn = (nByte >= 0) ? (size_t)nByte : strlen(zSql);
        int ukind = 0, tIdx = 0, cIdx = 0, lIdx = 0, iIdx = 0;
        if (vn_parse_update_message(zSql, zn, &ukind, &tIdx, &cIdx, &lIdx, &iIdx)) {
            vn_upd_store_stmt(*ppStmt, ukind, tIdx, cIdx, lIdx, iIdx);
        } else {
            vn_upd_clear_stmt(*ppStmt);
        }
    }
    if (tmp) free(tmp);
    if (tmpType) free(tmpType);
    return rc;
}

// ── (v6) 삭제된 사진·동영상(미디어) 행 레지스트리 ─────────────────────
// SQL 로 Message/OpenChatMessage 행을 읽을 때, 원본 type 에 삭제 비트(0x4000)가 있고
// 기본 타입이 텍스트(1)가 아니면 그 행의 (chatId, serverLogId) 를 기억해 둔다.
// (열 이름은 앱 스키마 실측: chatId / serverLogId — schema: CREATE TABLE Message(... chatId integer, serverLogId integer UNIQUE ...))
// 이후 셀 표시 시점에 ChatMessage.record → MessageRecord 의 (chatID, serverLogID) 로 조회한다.
//   · kind: 0 = Message(일반채팅), 1 = OpenChatMessage(오픈채팅) — SQL 에 openchatmessage 포함 여부
//   · chat 을 SELECT 목록에서 못 읽은 경우(0)에는 log 로만 매칭한다.
// (v17) 영구 저장 최대 2,000건 × kind 0·1(4,000칸) + 실시간 감지분까지 넉넉히 들어가도록 8192.
#define VN_MEDIA_RING 8192

typedef struct {
    long long chat;
    long long log;
    int kind;
} vn_media_key;

static vn_media_key *vnMediaRing = NULL;
static int vnMediaCount = 0;
static int vnMediaNext = 0;
static int vnMediaCaptured = 0;
static pthread_mutex_t vnMediaLock = PTHREAD_MUTEX_INITIALIZER;

// quiet=YES 면 첫 6회 로그 없이 링에만 등록한다(시작 시 영구 저장소 대량 로드용).
static void vn_media_add_ex(long long chat, long long log, int kind, BOOL quiet) {
    if (log <= 0) return;
    pthread_mutex_lock(&vnMediaLock);
    if (!vnMediaRing) {
        vnMediaRing = (vn_media_key *)calloc(VN_MEDIA_RING, sizeof(vn_media_key));
        if (!vnMediaRing) { pthread_mutex_unlock(&vnMediaLock); return; }
    }
    for (int i = 0; i < vnMediaCount; i++) {
        vn_media_key *k = &vnMediaRing[i];
        if (k->log == log && k->kind == kind && k->chat == chat) {
            pthread_mutex_unlock(&vnMediaLock);
            return;
        }
    }
    vn_media_key *slot = &vnMediaRing[vnMediaNext];
    slot->chat = chat;
    slot->log = log;
    slot->kind = kind;
    vnMediaNext = (vnMediaNext + 1) % VN_MEDIA_RING;
    if (vnMediaCount < VN_MEDIA_RING) vnMediaCount++;
    pthread_mutex_unlock(&vnMediaLock);
    if (!quiet) {
        int n = __atomic_fetch_add(&vnMediaCaptured, 1, __ATOMIC_RELAXED);
        if (n < 6) VNLog(@"[Vanish][SQL] deleted media registered (kind %d, chat %lld, log %lld)", kind, chat, log);
    }
}

static void vn_media_add(long long chat, long long log, int kind) {
    vn_media_add_ex(chat, log, kind, NO);
}

static BOOL vn_media_contains(long long chat, long long log, int kind) {
    if (log <= 0) return NO;
    BOOL found = NO;
    pthread_mutex_lock(&vnMediaLock);
    for (int i = 0; i < vnMediaCount; i++) {
        vn_media_key *k = &vnMediaRing[i];
        if (k->log != log || k->kind != kind) continue;
        if (k->chat == chat || k->chat == 0 || chat == 0) { found = YES; break; }
    }
    pthread_mutex_unlock(&vnMediaLock);
    return found;
}

// ── (v17) 삭제된 (chatId, logId) 영구 저장소 — NSUserDefaults "vanish.deleted.ids.v1" ────────
//   값: "chatId:logId" 문자열 배열(최근 2,000건 FIFO, 오래된 것부터 제거).
//   앱을 껐다 켜도 실시간으로 감지한 삭제 미디어의 [삭제됨] 배지가 유지되도록
//   시작 시 vn_deleted_store_load() 가 메모리 링(vn_media_add_ex, kind 0·1)으로 전부 올린다.
//   vn_media_contains 가 kind(0=일반, 1=오픈채팅)를 엄격히 비교하므로 두 kind 모두 등록한다.
static const NSUInteger vnDeletedStoreMax = 2000;
static NSMutableArray<NSString *> *vnDeletedIds = nil;
static NSMutableSet<NSString *> *vnDeletedIdSet = nil;
static pthread_mutex_t vnDeletedLock = PTHREAD_MUTEX_INITIALIZER;
static int vnDeletedStoreLogs = 0;

// 실시간 감지된 삭제 (chat, log): ① 메모리 링 등록 ② NSUserDefaults "chatId:logId" 추가(비동기 저장)
//   ③ 배지 즉시 갱신(메인큐 즉시 + 0.15초 뒤 1회). 이미 있으면 저장·로그 없이 갱신만 한다.
static void vn_persist_deleted_id(long long chat, long long log) {
    if (log <= 0) return;
    vn_media_add(chat, log, 0);
    vn_media_add(chat, log, 1);
    NSString *key = [NSString stringWithFormat:@"%lld:%lld", chat, log];
    BOOL added = NO;
    NSUInteger total = 0;
    NSArray<NSString *> *snapshot = nil;
    pthread_mutex_lock(&vnDeletedLock);
    if (!vnDeletedIds) {
        vnDeletedIds = [NSMutableArray array];
        vnDeletedIdSet = [NSMutableSet set];
    }
    if (![vnDeletedIdSet containsObject:key]) {
        [vnDeletedIds addObject:key];
        [vnDeletedIdSet addObject:key];
        while (vnDeletedIds.count > vnDeletedStoreMax) {
            NSString *old = vnDeletedIds.firstObject;
            if (old) [vnDeletedIdSet removeObject:old];
            [vnDeletedIds removeObjectAtIndex:0];
        }
        added = YES;
        snapshot = [vnDeletedIds copy];
    }
    total = vnDeletedIds.count;
    pthread_mutex_unlock(&vnDeletedLock);
    if (added) {
        // synchronize 대신 비동기 저장 — NSUserDefaults 는 thread-safe 이고 시스템이 주기적으로 기록한다.
        [[NSUserDefaults standardUserDefaults] setObject:snapshot forKey:kKeyDeletedIds];
        int k = __atomic_fetch_add(&vnDeletedStoreLogs, 1, __ATOMIC_RELAXED);
        if (k < 30) VNLog(@"[Vanish][persist] deleted id added chat=%lld log=%lld (total %lu)",
                          chat, log, (unsigned long)total);
    }
    vn_trigger_badge_refresh();
}

// (final-fast) 시작 로드 전용 배치 적재 — 잠금 1회로 kind 0·1 을 한 번에 넣는다.
//   vnDeletedIdSet 으로 같은 문자열은 이미 걸러졌고(우리 저장 형식은 "%lld:%lld" 로 유일),
//   2,000건 × 2회의 vn_media_add_ex O(n) 중복 스캔(최대 약 800만 회 비교 + 4,000회 잠금)을 없앤다.
static void vn_media_load_batch(const long long *chats, const long long *logs, NSUInteger n) {
    if (!chats || !logs || n == 0) return;
    pthread_mutex_lock(&vnMediaLock);
    if (!vnMediaRing) {
        vnMediaRing = (vn_media_key *)calloc(VN_MEDIA_RING, sizeof(vn_media_key));
        if (!vnMediaRing) { pthread_mutex_unlock(&vnMediaLock); return; }
    }
    for (NSUInteger i = 0; i < n; i++) {
        for (int kind = 0; kind <= 1; kind++) {
            vn_media_key *slot = &vnMediaRing[vnMediaNext];
            slot->chat = chats[i];
            slot->log = logs[i];
            slot->kind = kind;
            vnMediaNext = (vnMediaNext + 1) % VN_MEDIA_RING;
            if (vnMediaCount < VN_MEDIA_RING) vnMediaCount++;
        }
    }
    pthread_mutex_unlock(&vnMediaLock);
}

// (final-fast) 시작 시(메인큐 dispatch_async 블록 첫머리 — VNHookMediaBadge 보다 먼저) NSUserDefaults 에서
//   읽어 메모리 링에 전부 올린다. constructor 에서 동기로 돌지 않는다.
//   · @autoreleasepool 로 감싸 파싱 중 임시 객체를 일찍 해제한다.
//   · "chatId:logId" 파싱은 NSString rangeOfString:/substring/longLongValue 대신 UTF-8 C 문자열에서
//     strchr + strtoll 로 처리한다(문자열 객체 생성 없음 — longLongValue 와 같은 접두 숫자 파싱).
//   · 중복 제거는 기존 vnDeletedIdSet 그대로, 메모리 링 적재는 vn_media_load_batch 한 번으로.
static void vn_deleted_store_load(void) {
    @autoreleasepool {
        NSArray *arr = [[NSUserDefaults standardUserDefaults] arrayForKey:kKeyDeletedIds];
        if (![arr isKindOfClass:[NSArray class]]) arr = nil;
        NSUInteger cap = arr.count;
        long long *chats = NULL, *logs = NULL;
        const void **items = NULL;
        NSUInteger n = 0;

        if (cap > 0) {
            chats = (long long *)calloc(cap, sizeof(long long));
            logs  = (long long *)calloc(cap, sizeof(long long));
            items = (const void **)calloc(cap, sizeof(void *));
        }
        if (cap > 0 && chats && logs && items) {
            for (id item in arr) {
                if (n >= cap) break;
                if (![item isKindOfClass:[NSString class]]) continue;
                NSString *sk = (NSString *)item;
                const char *cs = sk.UTF8String;
                if (!cs) continue;
                const char *colon = strchr(cs, ':');
                if (!colon) continue;
                long long chat = strtoll(cs, NULL, 10);          // 콜론 앞 접두 숫자(없으면 0 — longLongValue 와 동일)
                long long log  = strtoll(colon + 1, NULL, 10);   // 콜론 뒤 접두 숫자(없으면 0)
                if (log <= 0) continue;
                chats[n] = chat;
                logs[n] = log;
                items[n] = (__bridge const void *)sk;            // arr 가 살아 있는 동안 유효
                n++;
            }
        }

        pthread_mutex_lock(&vnDeletedLock);
        if (!vnDeletedIds) {
            vnDeletedIds = [NSMutableArray array];
            vnDeletedIdSet = [NSMutableSet set];
        }
        long long *newChats = NULL, *newLogs = NULL;
        NSUInteger nNew = 0;
        if (n > 0) {
            newChats = (long long *)calloc(n, sizeof(long long));
            newLogs  = (long long *)calloc(n, sizeof(long long));
        }
        NSUInteger loaded = 0;
        for (NSUInteger i = 0; i < n; i++) {
            NSString *sk = (__bridge NSString *)items[i];
            if ([vnDeletedIdSet containsObject:sk]) continue;
            [vnDeletedIds addObject:sk];
            [vnDeletedIdSet addObject:sk];
            loaded++;
            if (newChats && newLogs) {
                newChats[nNew] = chats[i];
                newLogs[nNew] = logs[i];
                nNew++;
            }
        }
        while (vnDeletedIds.count > vnDeletedStoreMax) {
            NSString *old = vnDeletedIds.firstObject;
            if (old) [vnDeletedIdSet removeObject:old];
            [vnDeletedIds removeObjectAtIndex:0];
        }
        NSUInteger total = vnDeletedIds.count;
        pthread_mutex_unlock(&vnDeletedLock);

        if (nNew > 0) vn_media_load_batch(newChats, newLogs, nNew);
        if (newChats) free(newChats);
        if (newLogs) free(newLogs);
        if (chats) free(chats);
        if (logs) free(logs);
        if (items) free(items);

        VNLog(@"[Vanish][persist] loaded %lu deleted ids (total %lu)",
              (unsigned long)loaded, (unsigned long)total);
    }
}

static NSUInteger vn_deleted_store_count(void) {
    pthread_mutex_lock(&vnDeletedLock);
    NSUInteger n = vnDeletedIds ? vnDeletedIds.count : 0;
    pthread_mutex_unlock(&vnDeletedLock);
    return n;
}

// 같은 stmt 의 컬럼 이름(대소문자 무시)으로 컬럼 인덱스 찾기
static int vn_find_column_ci(vn_lane *L, sqlite3_stmt *stmt, const char *want) {
    if (!L || !stmt || !L->column_count || !L->column_name || !want) return -1;
    int n = L->column_count(stmt);
    for (int k = 0; k < n && k < 256; k++) {
        const char *nm = L->column_name(stmt, k);
        if (!nm) continue;
        size_t i = 0;
        while (nm[i] && want[i] && vn_lc((unsigned char)nm[i]) == (unsigned char)want[i]) i++;
        if (nm[i] == 0 && want[i] == 0) return k;
    }
    return -1;
}

// 원본 type 값이 삭제 비트(0x4000)를 가진 '텍스트가 아닌' 메시지 행이면 (chatId, serverLogId) 를
// 레지스트리에 기록한다. (텍스트 삭제 행은 기존 v4/v5 복호화·접두사 경로가 담당)
static void vn_capture_deleted_media(vn_lane *L, sqlite3_stmt *stmt, const char *sql, long long base) {
    if (!L || !stmt || !sql || base <= 0) return;
    if (base == 1) return;                    // 순수 텍스트
    if (!vn_sql_is_message_read(sql)) return;
    int li = vn_find_column_ci(L, stmt, "serverlogid");
    if (li < 0) li = vn_find_column_ci(L, stmt, "server_log_id");
    if (li < 0) return;
    int ci = vn_find_column_ci(L, stmt, "chatid");
    if (ci < 0) ci = vn_find_column_ci(L, stmt, "chat_id");
    long long log = L->column_int64(stmt, li);
    long long chat = (ci >= 0) ? L->column_int64(stmt, ci) : 0;
    int kind = vn_has_ci(sql, strlen(sql), "openchatmessage") ? 1 : 0;
    vn_media_add(chat, log, kind);
}

// (v15) UPDATE "Message"/"OpenChatMessage" bind 감시 — type 0x4000(삭제 비트)인 비텍스트 행이면
//   chatId/serverLogId 를 모아 vn_media_add 로 등록하고 화면 배지를 다시 그린다.
static void vn_upd_bind_check(vn_lane *L, sqlite3_stmt *stmt, int idx, long long value) {
    if (__atomic_load_n(&vnUpdArmed, __ATOMIC_RELAXED) <= 0) return;
    int fire = 0, kind = 0;
    long long chat = 0, log = 0, rowId = 0;
    pthread_mutex_lock(&vnUpdLock);
    vn_upd_entry *e = NULL;
    for (int i = 0; i < VN_UPD_RING; i++) {
        if (vnUpdRing[i].valid && vnUpdRing[i].stmt == stmt) { e = &vnUpdRing[i]; break; }
    }
    if (e) {
        if (idx == 1) { e->hit = 0; e->fired = 0; e->chat = 0; e->log = 0; e->rowId = 0; }
        if (idx == e->typeIdx && (value & 0x4000LL) != 0 && (value & 0x3fffLL) != 1) e->hit = 1;
        if (e->chatIdx > 0 && idx == e->chatIdx) e->chat = value;
        if (e->logIdx > 0 && idx == e->logIdx) e->log = value;
        if (e->idIdx > 0 && idx == e->idIdx) e->rowId = value;
        if (e->hit && !e->fired && (e->log != 0 || e->rowId != 0)) {
            e->fired = 1;
            fire = 1;
            kind = e->kind;
            chat = e->chat;
            log = e->log;
            rowId = e->rowId;
        }
    }
    pthread_mutex_unlock(&vnUpdLock);
    if (!fire) return;
    if (log != 0) {
        vn_persist_deleted_id(chat, log);
        int k = __atomic_fetch_add(&vnUpdMediaLogs, 1, __ATOMIC_RELAXED);
        if (k < 20) VNLog(@"[Vanish][SQL] UPDATE deleted media registered (kind %d, chat %lld, log %lld)", kind, chat, log);
    } else if (rowId != 0) {
        vn_upd_lookup_media(L, stmt, rowId, kind);
    }
    vn_trigger_badge_refresh();
}

static int vn_bind_impl(vn_lane *L, sqlite3_stmt *stmt, int idx, long long value) {
    if (!L->bind_int64) return 0;
    // (v15) UPDATE "Message"/"OpenChatMessage" type 0x4000 감지 → 미디어 등록 + 화면 갱신
    if (stmt) vn_upd_bind_check(L, stmt, idx, value);
    if (value == 0x4000 && vnProjectionEnabled && stmt) {
        const char *sql = vn_stmt_sql(L, stmt);
        if (sql && vn_sql_is_message_read(sql)) {
            int maskIdx = vn_mask_param_index(sql);
            if (maskIdx > 0 && maskIdx == idx) {
                int k = __atomic_fetch_add(&vnBindNeutralized, 1, __ATOMIC_RELAXED);
                if (k < 4) VNLog(@"[Vanish][SQL] deletedMask bind #%d 16384 -> 0", idx);
                return L->bind_int64(stmt, idx, 0);
            }
        }
    }
    return L->bind_int64(stmt, idx, value);
}

// (v17) WRITE bind_text 진단 로그 제거 — 원본 sqlite3_bind_text 로 그대로 넘긴다.
static int vn_bind_text_impl(vn_lane *L, sqlite3_stmt *stmt, int idx, const char *text, int nByte,
                             void (*destructor)(void *)) {
    if (!L->bind_text) return 0;
    return L->bind_text(stmt, idx, text, nByte, destructor);
}

static long long vn_column_impl(vn_lane *L, sqlite3_stmt *stmt, int iCol) {
    if (!L->column_int64) return 0;
    long long v = L->column_int64(stmt, iCol);
    if (!vnProjectionEnabled || !stmt) return v;
    if ((v & 0x4000LL) == 0) return v;
    long long base = v & ~0x4000LL;      // 0x8000(illegalBlinded)은 그대로 둔다
    if (base <= 0 || base >= 0x4000) return v;
    const char *cn = L->column_name ? L->column_name(stmt, iCol) : NULL;
    if (!cn || strcmp(cn, "type") != 0) return v;
    const char *sql = vn_stmt_sql(L, stmt);
    if (!sql || !vn_sql_is_message_read(sql)) return v;
    // (v6) 삭제된 사진·동영상 행이면 (chatId, serverLogId) 를 기억해 둔다(미디어 배지용).
    if (vnBadgeEnabled) vn_capture_deleted_media(L, stmt, sql, base);
    int k = __atomic_fetch_add(&vnColumnMasked, 1, __ATOMIC_RELAXED);
    if (k < 6) VNLog(@"[Vanish][SQL] type %lld -> %lld (col %d)", v, base, iCol);
    return base;
}

// ─────────────────────────────────────────────────────────────────────────
// (v4) 삭제된 메시지 채팅창 구분 표시 — 텍스트 말풍선 앞에 "[삭제됨] "
//   · 대상을 엄격히 좁힌다:
//       (1) 설정 토글 vanish.deleted.badge (기본 ON)
//       (2) sqlite3_sql(stmt) 이 Message(또는 OpenChatMessage) SELECT
//       (3) 지금 읽는 컬럼 이름이 "message"
//       (4) 같은 행의 같은 Stmt 에서 "type" 컬럼을 찾아 ‘원본(마스킹 전)’ 값을
//           sqlite3_column_int64 로 읽어 (type & 0x4000) != 0 && (type & 0x3fff) == 1
//           즉 ‘삭제된 순수 텍스트 메시지’ 일 때만
//       (5) 본문이 비어있지 않고, 앞 공백을 뺀 첫 글자가 '{' (JSON payload)가 아닐 때
//   · 버퍼 수명: 스레드 로컬 링버퍼(8칸, 필요시 realloc). sqlite3_column_text 가 돌려주는
//     포인터는 다음 step/reset/finalize 까지 유효하므로 그보다 짧게만 살아도 되고,
//     같은 스레드에서 연달아 읽어도 앞 포인터가 덮이지 않게 링으로 돌린다.
//   · sqlite3_column_bytes 도 같이 훅해서 같은 조건이면 ‘접두사 바이트 수’를 더해 돌려준다
//     (길이를 column_bytes 로 얻는 호출자가 잘린 문자열을 만들지 않도록).
#define VN_BADGE_PREFIX     "[삭제됨] "
#define VN_BADGE_PREFIX_LEN 12
#define VN_BADGE_RING       8
#define VN_BADGE_MAX_BYTES  (1u << 20)

static __thread char   *vnBadgeBuf[VN_BADGE_RING];
static __thread size_t  vnBadgeCap[VN_BADGE_RING];
static __thread int     vnBadgeNext = 0;

static __thread sqlite3_stmt *vnTypeStmt = NULL;
static __thread const char   *vnTypeSql = NULL;
static __thread int           vnTypeIdx = -1;

static BOOL vn_colname_is(const char *name, const char *want) {
    if (!name || !want) return NO;
    size_t i = 0;
    for (; name[i] && want[i]; i++) {
        if (vn_lc((unsigned char)name[i]) != vn_lc((unsigned char)want[i])) return NO;
    }
    return name[i] == 0 && want[i] == 0;
}

// 같은 행의 "type" 컬럼 인덱스 — stmt 별 1개 캐시 (세션 스레드마다 마지막 stmt 하나만)
static int vn_type_column(vn_lane *L, sqlite3_stmt *stmt) {
    if (!L->column_count || !L->column_name) return -1;
    const char *sql = vn_stmt_sql(L, stmt);
    if (stmt == vnTypeStmt && sql == vnTypeSql && vnTypeIdx >= 0) {
        if (vn_colname_is(L->column_name(stmt, vnTypeIdx), "type")) return vnTypeIdx;
    }
    int count = L->column_count(stmt);
    int found = -1;
    for (int k = 0; k < count && k < 256; k++) {
        if (vn_colname_is(L->column_name(stmt, k), "type")) { found = k; break; }
    }
    vnTypeStmt = stmt; vnTypeSql = sql; vnTypeIdx = found;
    return found;
}

// (v5) 배지 적용 구분
//   OpenChatMessage  : 본문이 평문 → SQL 컬럼에서 바로 "[삭제됨] " 접두사
//   Message(일반채팅): 본문이 암호문 → 원본 문자열을 기억해 두고, 앱이
//                      +[KAODatabaseCrypto decryptWithIdentifier:source:] 로 복호화한 뒤 접두사
//   (근거: 26.11.0 의 일반 방 읽기는 kind==0 일 때 KAODatabaseCrypto 로 본문을 복호화한다)
typedef NS_ENUM(int, VNBadgeKind) {
    VNBadgeNone = 0,
    VNBadgeOpenChatPrefix = 1,
    VNBadgeNormalEncrypted = 2,
};

static BOOL vn_sql_has_openchat(const char *sql) {
    if (!sql) return NO;
    return vn_has_ci(sql, strlen(sql), "openchatmessage");
}

static VNBadgeKind vn_badge_kind(vn_lane *L, sqlite3_stmt *stmt, int iCol) {
    if (!vnProjectionEnabled || !vnBadgeEnabled || !L || !stmt) return VNBadgeNone;
    if (!L->column_name || !L->column_int64 || !L->column_text) return VNBadgeNone;
    if (!vn_colname_is(L->column_name(stmt, iCol), "message")) return VNBadgeNone;
    const char *sql = vn_stmt_sql(L, stmt);
    if (!sql || !vn_sql_is_message_read(sql)) return VNBadgeNone;
    int ti = vn_type_column(L, stmt);
    if (ti < 0 || ti == iCol) return VNBadgeNone;
    long long t = L->column_int64(stmt, ti);        // 원본(0x4000 마스킹 전) 값
    if ((t & 0x4000LL) == 0) return VNBadgeNone;    // 삭제 비트 없음
    if ((t & 0x3fffLL) != 1) return VNBadgeNone;    // 순수 텍스트 메시지만
    return vn_sql_has_openchat(sql) ? VNBadgeOpenChatPrefix : VNBadgeNormalEncrypted;
}

// ---- v5: 일반채팅 삭제 텍스트의 원본(암호문) 문자열 기억 레지스트리 ----
static NSMutableSet<NSString *> *vnDeletedSources = nil;
static NSMutableArray<NSString *> *vnDeletedSourceOrder = nil;
static const NSUInteger vnDeletedSourceMax = 512;

static NSObject *vnSrcLockObj(void) {
    static NSObject *o = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ o = [NSObject new]; });
    return o;
}

static void vn_register_deleted_source(const char *txt, int len) {
    if (!txt || len <= 0) return;
    NSString *s = [[NSString alloc] initWithBytes:txt length:(NSUInteger)len encoding:NSUTF8StringEncoding];
    if (!s || s.length == 0) return;
    @synchronized(vnSrcLockObj()) {
        if (!vnDeletedSources) {
            vnDeletedSources = [NSMutableSet set];
            vnDeletedSourceOrder = [NSMutableArray array];
        }
        if ([vnDeletedSources containsObject:s]) return;
        if (vnDeletedSourceOrder.count >= vnDeletedSourceMax) {
            NSString *old = vnDeletedSourceOrder.firstObject;
            if (old) {
                [vnDeletedSourceOrder removeObjectAtIndex:0];
                [vnDeletedSources removeObject:old];
            }
        }
        [vnDeletedSourceOrder addObject:s];
        [vnDeletedSources addObject:s];
    }
    int k = __atomic_fetch_add(&vnBadgeCaptured, 1, __ATOMIC_RELAXED);
    if (k < 6) VNLog(@"[Vanish][SQL] normal-chat deleted source captured (len %d)", len);
}

static BOOL vn_is_deleted_source(NSString *s) {
    if (!s) return NO;
    BOOL found = NO;
    @synchronized(vnSrcLockObj()) {
        found = vnDeletedSources ? [vnDeletedSources containsObject:s] : NO;
    }
    return found;
}

// ---- v5: KAODatabaseCrypto +decryptWithIdentifier:source: 훅 ----
// 일반채팅(Message) 본문은 저장값이 암호문이라, 앱이 복호화한 '뒤'에 접두사를 붙여야 한다.
typedef id (*VNCryptIMP)(id, SEL, id, id);
static VNCryptIMP vnCryptOrig = NULL;
static BOOL vnCryptHooked = NO;

static id vn_decrypt_source_impl(id self, SEL _cmd, id identifier, id source) {
    id plain = vnCryptOrig ? vnCryptOrig(self, _cmd, identifier, source) : nil;
    if (!vnProjectionEnabled || !vnBadgeEnabled || !plain) return plain;
    if (![plain isKindOfClass:[NSString class]] || ![source isKindOfClass:[NSString class]]) return plain;
    NSString *ps = (NSString *)plain;
    if (ps.length == 0 || [ps hasPrefix:@"[삭제됨] "]) return plain;
    if (!vn_is_deleted_source((NSString *)source)) return plain;
    int k = __atomic_fetch_add(&vnBadgeApplied, 1, __ATOMIC_RELAXED);
    if (k < 6) VNLog(@"[Vanish][SQL] deleted badge applied after decrypt (len %lu)", (unsigned long)ps.length);
    return [@"[삭제됨] " stringByAppendingString:ps];
}

static void VNHookCryptoDecrypt(void) {
    if (vnCryptHooked) return;
    // (final-fast) NSClassFromString/NSSelectorFromString 대신 런타임 직접 조회(할당 없음).
    Class cls = objc_getClass("KAODatabaseCrypto");
    if (!cls) return;
    SEL sel = sel_registerName("decryptWithIdentifier:source:");
    Method m = class_getClassMethod(cls, sel);
    if (!m) return;
    vnCryptOrig = (VNCryptIMP)method_getImplementation(m);
    if (!vnCryptOrig) return;
    method_setImplementation(m, (IMP)vn_decrypt_source_impl);
    vnCryptHooked = YES;
}

static BOOL vn_badge_text_ok(const char *txt, int len) {
    if (!txt || len <= 0) return NO;
    if ((size_t)len > VN_BADGE_MAX_BYTES) return NO;
    int p = 0;
    while (p < len && (txt[p] == ' ' || txt[p] == '\t' || txt[p] == '\n' || txt[p] == '\r')) p++;
    if (p >= len) return NO;
    if (txt[p] == '{') return NO;                   // JSON payload 는 건드리지 않는다
    return YES;
}

static char *vn_badge_wrap(const char *txt, int len, int *outLen) {
    int slot = vnBadgeNext;
    vnBadgeNext = (vnBadgeNext + 1) % VN_BADGE_RING;
    size_t need = (size_t)len + VN_BADGE_PREFIX_LEN + 1;
    if (vnBadgeCap[slot] < need) {
        char *nb = (char *)realloc(vnBadgeBuf[slot], need);
        if (!nb) return NULL;
        vnBadgeBuf[slot] = nb;
        vnBadgeCap[slot] = need;
    }
    memcpy(vnBadgeBuf[slot], VN_BADGE_PREFIX, VN_BADGE_PREFIX_LEN);
    memcpy(vnBadgeBuf[slot] + VN_BADGE_PREFIX_LEN, txt, (size_t)len);
    vnBadgeBuf[slot][VN_BADGE_PREFIX_LEN + len] = '\0';
    if (outLen) *outLen = VN_BADGE_PREFIX_LEN + len;
    return vnBadgeBuf[slot];
}

static const char *vn_column_text_impl(vn_lane *L, sqlite3_stmt *stmt, int iCol) {
    if (!L->column_text) return NULL;
    const char *txt = L->column_text(stmt, iCol);
    if (!txt) return txt;
    VNBadgeKind kind = vn_badge_kind(L, stmt, iCol);
    if (kind == VNBadgeNone) return txt;
    int len = L->column_bytes ? L->column_bytes(stmt, iCol) : (int)strlen(txt);
    if (kind == VNBadgeNormalEncrypted) {
        // 일반채팅: 암호문 원본은 건드리지 않고 기억만 해 둔다(복호화 후 접두사).
        if (len > 0 && (size_t)len <= VN_BADGE_MAX_BYTES) vn_register_deleted_source(txt, len);
        return txt;
    }
    if (!vn_badge_text_ok(txt, len)) return txt;
    int outLen = 0;
    char *wrapped = vn_badge_wrap(txt, len, &outLen);
    if (!wrapped) return txt;
    int k = __atomic_fetch_add(&vnBadgeApplied, 1, __ATOMIC_RELAXED);
    if (k < 6) VNLog(@"[Vanish][SQL] deleted badge applied (col %d, len %d)", iCol, len);
    return wrapped;
}

static int vn_column_bytes_impl(vn_lane *L, sqlite3_stmt *stmt, int iCol) {
    int bytes = L->column_bytes ? L->column_bytes(stmt, iCol) : 0;
    // SQL 단계에서 접두사를 실제로 붙이는 경우(오픈채팅 평문)에만 길이를 보정한다.
    if (vn_badge_kind(L, stmt, iCol) != VNBadgeOpenChatPrefix || !L->column_text) return bytes;
    const char *txt = L->column_text(stmt, iCol);
    if (!vn_badge_text_ok(txt, bytes)) return bytes;
    return bytes + VN_BADGE_PREFIX_LEN;
}

// 라이브러리(lane)별 훅 함수 — GOT 슬롯마다 서로 다른 원본을 불러야 하므로 2벌을 만든다.
#define VN_LANE_HOOKS(tag, lane)                                                                   \
static int vn_##tag##_prepare(sqlite3 *db, const char *z, int n, sqlite3_stmt **pp,               \
                              const char **pt) {                                                   \
    return vn_prepare_impl(&lane, 0, db, z, n, 0, pp, pt);                                         \
}                                                                                                  \
static int vn_##tag##_prepare_v2(sqlite3 *db, const char *z, int n, sqlite3_stmt **pp,            \
                                 const char **pt) {                                                \
    return vn_prepare_impl(&lane, 1, db, z, n, 0, pp, pt);                                         \
}                                                                                                  \
static int vn_##tag##_prepare_v3(sqlite3 *db, const char *z, int n, unsigned int fl,              \
                                 sqlite3_stmt **pp, const char **pt) {                             \
    return vn_prepare_impl(&lane, 2, db, z, n, fl, pp, pt);                                        \
}                                                                                                  \
static int vn_##tag##_bind_int64(sqlite3_stmt *st, int i, long long v) {                           \
    return vn_bind_impl(&lane, st, i, v);                                                          \
}                                                                                                  \
static int vn_##tag##_bind_text(sqlite3_stmt *st, int i, const char *v, int n, void (*d)(void *)) { \
    return vn_bind_text_impl(&lane, st, i, v, n, d);                                               \
}                                                                                                  \
static long long vn_##tag##_column_int64(sqlite3_stmt *st, int i) {                                \
    return vn_column_impl(&lane, st, i);                                                           \
}                                                                                                  \
static const char *vn_##tag##_column_text(sqlite3_stmt *st, int i) {                               \
    return vn_column_text_impl(&lane, st, i);                                                      \
}                                                                                                  \
static int vn_##tag##_column_bytes(sqlite3_stmt *st, int i) {                                      \
    return vn_column_bytes_impl(&lane, st, i);                                                     \
}

VN_LANE_HOOKS(grdb, vnLaneGRDB)
VN_LANE_HOOKS(main, vnLaneMain)

#pragma mark 2-b) Mach-O 심볼 포인터(GOT) 리바인딩

static BOOL vn_section_is_pointer_table(const char *name) {
    static const char *names[] = {
        "__got", "__auth_got", "__nl_symbol_ptr", "__la_symbol_ptr", "__auth_ptr"
    };
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
        if (strcmp(name, names[i]) == 0) return YES;
    }
    return NO;
}

static const char *vn_base_name(const char *path) {
    if (!path) return "";
    const char *slash = strrchr(path, '/');
    return slash ? slash + 1 : path;
}

static BOOL vn_ends_with(const char *s, const char *suffix) {
    if (!s || !suffix) return NO;
    size_t a = strlen(s), b = strlen(suffix);
    return a >= b && memcmp(s + a - b, suffix, b) == 0;
}

// GRDBSQLCipher.framework 은 SQLCipher.framework 를 재수출하는 래퍼라서
// dladdr 로 보이는 라이브러리 이름은 "SQLCipher" 다. 둘 다 같은 것으로 친다.
static BOOL vn_libname_matches(const char *dliFname, const char *baseName) {
    const char *bn = vn_base_name(dliFname);
    if (strcmp(bn, baseName) == 0) return YES;
    if (strcmp(baseName, "GRDBSQLCipher") == 0 && strcmp(bn, "SQLCipher") == 0) return YES;
    return NO;
}

// (final-fast) 리바인딩 항목 1개 — 심볼명·대체 함수·dlsym 원본 주소·원본 캡처 위치.
typedef struct {
    const char *symName;
    void       *replacement;
    void       *realHint;
    void      **realOut;      // NULL 이 아니면 '처음 만난 원본 주소'를 한 번만 기록
} vn_rebind_spec;

#define VN_REBIND_MAX_SPECS 16
#define VN_REBIND_MAX_HITS  64

#ifndef LC_DYLD_CHAINED_FIXUPS
#define LC_DYLD_CHAINED_FIXUPS 0x80000034
#endif

// (final-fast) 이미지의 chained-fixups imports 표에서 specs[] 의 심볼명(앞 '_' 생략)이 실제로 import 되는지
//   한 번의 순회로 비트마스크를 만들어 돌려준다. 표가 없거나(구형 바이너리)·형식 미지원·범위 검사 실패면
//   *known=NO 로 두고 0 을 돌려준다(호출자는 예전처럼 dladdr 이름 대조 폴백을 그대로 돌린다).
//   근거: 본문 바이너리는 __got 37,646칸이지만 sqlite3_* import 는 prepare·column_int64·column_text·
//   column_bytes 4개뿐이라, dlsym 주소 비교가 빗나간 prepare_v2/v3·bind_int64·bind_text 의 dladdr 전수
//   폴백(4 × 37,646회)은 끝까지 헛수고였다. GRDB 는 반대로 prepare 만 import 하지 않는다.
static uint32_t vn_image_import_mask(const struct mach_header_64 *mh, const vn_rebind_spec *specs,
                                     int nSpec, BOOL *known) {
    if (known) *known = NO;
    if (!mh || !specs || nSpec <= 0) return 0;
    const uint8_t *base = (const uint8_t *)mh;
    const uint8_t *fix = NULL;
    uint32_t fixSize = 0;
    for (uint32_t i = 0, off = 0; i < mh->ncmds; i++) {
        const struct load_command *c = (const struct load_command *)(base + sizeof(struct mach_header_64) + off);
        if (c->cmdsize < sizeof(struct load_command)) return 0;
        if (c->cmd == LC_DYLD_CHAINED_FIXUPS) {
            uint32_t dataoff = 0, datasize = 0;
            memcpy(&dataoff, (const uint8_t *)c + 8, 4);
            memcpy(&datasize, (const uint8_t *)c + 12, 4);
            if (datasize > 64u * 1024u * 1024u) return 0;
            fix = base + dataoff;
            fixSize = datasize;
            break;
        }
        off += c->cmdsize;
    }
    if (!fix || fixSize < 28) return 0;
    uint32_t version = 0, imports_off = 0, symbols_off = 0, imports_count = 0;
    uint32_t imports_format = 0, symbols_format = 0;
    memcpy(&version, fix + 0, 4);
    memcpy(&imports_off, fix + 8, 4);
    memcpy(&symbols_off, fix + 12, 4);
    memcpy(&imports_count, fix + 16, 4);
    memcpy(&imports_format, fix + 20, 4);
    memcpy(&symbols_format, fix + 24, 4);
    if (version != 0 || symbols_format != 0) return 0;   // 압축(lzma/zlib) 이름 표는 해석하지 않는다
    uint32_t entSize = (imports_format == 1) ? 4u : (imports_format == 2 ? 8u : (imports_format == 3 ? 16u : 0u));
    if (entSize == 0 || imports_count == 0 || imports_count > 200000u) return 0;
    if ((uint64_t)imports_off + (uint64_t)imports_count * entSize > (uint64_t)fixSize) return 0;
    if (symbols_off >= fixSize) return 0;
    if (known) *known = YES;

    uint32_t full = (nSpec >= 32) ? 0xffffffffu : ((1u << nSpec) - 1u);
    uint32_t mask = 0;
    for (uint32_t i = 0; i < imports_count && mask != full; i++) {
        const uint8_t *e = fix + imports_off + (size_t)i * entSize;
        uint32_t nameOff = 0;
        if (imports_format == 1) {
            uint32_t v; memcpy(&v, e, 4); nameOff = v >> 9;
        } else if (imports_format == 2) {
            uint32_t v; memcpy(&v, e, 4); nameOff = (v >> 9) & 0x7FFFFFu;
        } else {
            uint64_t v; memcpy(&v, e, 8); nameOff = (uint32_t)(v >> 32);
        }
        uint64_t no = (uint64_t)symbols_off + nameOff;
        if (no >= fixSize) continue;
        const char *nm = (const char *)(fix + no);
        size_t remain = (size_t)(fixSize - no);
        size_t len = 0;
        while (len < remain && nm[len] != '\0') len++;
        if (len == 0 || len >= remain) continue;      // 널 종료가 범위 밖이면 건너뜀
        const char *sym = (nm[0] == '_') ? nm + 1 : nm;
        for (int e2 = 0; e2 < nSpec && e2 < 32; e2++) {
            if (mask & (1u << e2)) continue;
            if (strcmp(sym, specs[e2].symName) == 0) mask |= (1u << e2);
        }
    }
    return mask;
}

// 슬롯 값이 (a) 라이브러리에서 dlsym 한 주소와 같거나 (b) dladdr 로 보면 그 라이브러리의
// 같은 이름 심볼이면 그 슬롯을 우리 함수로 바꾼다. (b)는 주소 비교가 빗나가도 잡아 준다.
// 처음 만난 원본 주소는 realOut 으로 돌려준다(그 이미지가 실제로 부르던 함수).
//
// (final-fast) 이전에는 심볼마다 이 함수를 따로 불러 이미지의 로드 커맨드·포인터 테이블 전체를
//   심볼 8개만큼 다시 훑었고(본문 __got 37,646칸 × 8 = 약 30만 칸), 주소가 맞지 않는 심볼은
//   칸마다 dladdr 를 불러 더 느렸다. 이제는 이미지·섹션을 한 번만 훑으면서 후보 주소를 모두
//   비교하고, 주소 비교가 하나도 안 맞은 심볼이 있을 때만 같은 순회에서 칸당 dladdr 1회로
//   이름을 대조한다.
static int vn_rebind_image_batch(const struct mach_header_64 *mh, vn_rebind_spec *specs, int nSpec,
                                 const char *libPath) {
    if (!mh || !specs || nSpec <= 0) return 0;
    if (nSpec > VN_REBIND_MAX_SPECS) nSpec = VN_REBIND_MAX_SPECS;
    const uint8_t *base = (const uint8_t *)mh;
    const char *baseName = vn_base_name(libPath);

    uintptr_t textVmaddr = 0;
    BOOL haveText = NO;
    for (uint32_t i = 0, off = 0; i < mh->ncmds; i++) {
        const struct load_command *c = (const struct load_command *)(base + sizeof(struct mach_header_64) + off);
        off += c->cmdsize;
        if (c->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)c;
            if (strncmp(seg->segname, "__TEXT", 16) == 0) {
                textVmaddr = (uintptr_t)seg->vmaddr;
                haveText = YES;
                break;
            }
        }
    }
    if (!haveText) return 0;

    uintptr_t realAddr[VN_REBIND_MAX_SPECS];
    uintptr_t realMasked[VN_REBIND_MAX_SPECS];
    BOOL active[VN_REBIND_MAX_SPECS];
    BOOL anyActive = NO;
    for (int e = 0; e < nSpec; e++) {
        active[e] = (specs[e].realHint != NULL && specs[e].replacement != NULL);
        realAddr[e] = (uintptr_t)specs[e].realHint;
        realMasked[e] = realAddr[e] & 0x0000FFFFFFFFFFFFULL;
        if (active[e]) anyActive = YES;
    }
    if (!anyActive) return 0;

    // (final-fast) 이 이미지가 실제로 import 하는 심볼 비트마스크(표를 못 읽으면 importsKnown=NO).
    BOOL importsKnown = NO;
    uint32_t importMask = vn_image_import_mask(mh, specs, nSpec, &importsKnown);

    int rebound = 0;
    for (uint32_t i = 0, off = 0; i < mh->ncmds; i++) {
        const struct load_command *c = (const struct load_command *)(base + sizeof(struct mach_header_64) + off);
        off += c->cmdsize;
        if (c->cmd != LC_SEGMENT_64) continue;
        const struct segment_command_64 *seg = (const struct segment_command_64 *)c;
        BOOL isConst = (strncmp(seg->segname, "__DATA_CONST", 16) == 0 ||
                        strncmp(seg->segname, "__AUTH_CONST", 16) == 0);
        const struct section_64 *sec = (const struct section_64 *)((const uint8_t *)seg +
                                                                   sizeof(struct segment_command_64));
        for (uint32_t s = 0; s < seg->nsects; s++, sec++) {
            char sname[17];
            memcpy(sname, sec->sectname, 16);
            sname[16] = '\0';
            if (!vn_section_is_pointer_table(sname)) continue;
            if (sec->size < 8) continue;

            uintptr_t start = (uintptr_t)base + ((uintptr_t)sec->addr - textVmaddr);
            size_t count = (size_t)(sec->size / 8);

            // 섹션당 심볼별 최대 64개 — 이전 구현과 동일.
            size_t hitIdx[VN_REBIND_MAX_SPECS][VN_REBIND_MAX_HITS];
            int hits[VN_REBIND_MAX_SPECS];
            memset(hits, 0, sizeof(hits));

            // 1차: 주소 비교만으로 모든 심볼의 슬롯을 한 순회에서 찾는다 (dladdr 호출 없음).
            for (size_t k = 0; k < count; k++) {
                uintptr_t cur = 0;
                memcpy(&cur, (const void *)(start + k * 8), sizeof(cur));
                if (cur == 0) continue;
                uintptr_t curMasked = cur & 0x0000FFFFFFFFFFFFULL;
                for (int e = 0; e < nSpec; e++) {
                    if (!active[e] || hits[e] >= VN_REBIND_MAX_HITS) continue;
                    if (cur == realAddr[e] || curMasked == realMasked[e]) {
                        hitIdx[e][hits[e]++] = k;
                    }
                }
            }
            // 2차(주소가 빗나간 심볼이 있을 때만): 칸마다 dladdr 1회, 이름·라이브러리 대조.
            //   1차에서 하나도 못 찾은 심볼만 이름으로 찾는다(찾기 시작하면 그 심볼의 추가 슬롯도 계속 누적).
            //   (final-fast) 이 이미지가 import 하지 않는 심볼은 __got 에 슬롯 자체가 없으므로 이름 대조를 건너뛴다.
            BOOL needName[VN_REBIND_MAX_SPECS];
            int pending = 0;
            for (int e = 0; e < nSpec; e++) {
                needName[e] = (active[e] && hits[e] == 0);
                if (needName[e] && importsKnown && !(importMask & (1u << e))) needName[e] = NO;
                if (needName[e]) pending++;
            }
            if (pending > 0 && baseName && baseName[0]) {
                for (size_t k = 0; k < count; k++) {
                    uintptr_t cur = 0;
                    memcpy(&cur, (const void *)(start + k * 8), sizeof(cur));
                    if (cur == 0) continue;
                    BOOL already = NO;      // 1차에서 이미 다른(또는 같은) 심볼 슬롯으로 잡힌 칸
                    for (int e = 0; e < nSpec && !already; e++) {
                        if (!active[e] || hits[e] == 0) continue;
                        for (int h = 0; h < hits[e]; h++) {
                            if (hitIdx[e][h] == k) { already = YES; break; }
                        }
                    }
                    if (already) continue;
                    Dl_info info;
                    if (!dladdr((const void *)cur, &info) || !info.dli_sname || !info.dli_fname) continue;
                    if (!vn_libname_matches(info.dli_fname, baseName)) continue;
                    for (int e = 0; e < nSpec; e++) {
                        if (!needName[e] || hits[e] >= VN_REBIND_MAX_HITS) continue;
                        if (strcmp(info.dli_sname, specs[e].symName) == 0) {
                            hitIdx[e][hits[e]++] = k;
                            if (hits[e] == 1) pending--;
                        }
                    }
                    if (pending <= 0) break;
                }
            }

            int secHits = 0;
            for (int e = 0; e < nSpec; e++) secHits += hits[e];
            if (secHits == 0) continue;

            vm_size_t pageSize = vm_page_size;
            vm_address_t pg = (vm_address_t)start & ~((vm_address_t)pageSize - 1);
            vm_address_t pgEnd = ((vm_address_t)start + (vm_address_t)sec->size + pageSize - 1) &
                                 ~((vm_address_t)pageSize - 1);
            if (isConst) {
                kern_return_t kr = vm_protect(mach_task_self(), pg, (vm_size_t)(pgEnd - pg),
                                              FALSE, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
                if (kr != KERN_SUCCESS) continue;   // 이 섹션만 건너뜀 (fail-open)
            }
            for (int e = 0; e < nSpec; e++) {
                for (int h = 0; h < hits[e]; h++) {
                    uintptr_t *slot = (uintptr_t *)(start + hitIdx[e][h] * 8);
                    uintptr_t cur = 0;
                    memcpy(&cur, slot, sizeof(cur));
                    if (specs[e].realOut && *specs[e].realOut == NULL) *specs[e].realOut = (void *)cur;
                    uintptr_t newv = (uintptr_t)specs[e].replacement;
                    memcpy(slot, &newv, sizeof(newv));
                    rebound++;
                }
            }
            if (isConst) {
                vm_protect(mach_task_self(), pg, (vm_size_t)(pgEnd - pg), FALSE, VM_PROT_READ);
            }
        }
    }
    vnReboundSlots += rebound;
    return rebound;
}

static BOOL vn_lane_load(vn_lane *L, const char *imagePath) {
    if (!L || !imagePath) return NO;
    memset(L, 0, sizeof(*L));
    L->libName = imagePath;
    // 이미 로드된 이미지의 핸들만 얻는다(새로 dlopen 하지 않는다).
    L->handle = dlopen(imagePath, RTLD_NOLOAD | RTLD_NOW);
    if (!L->handle) return NO;   // 실패 진단은 메인큐 요약 로그에 남긴다
    L->prepare      = (int (*)(sqlite3 *, const char *, int, sqlite3_stmt **, const char **))
                      dlsym(L->handle, "sqlite3_prepare");
    L->prepare_v2   = (int (*)(sqlite3 *, const char *, int, sqlite3_stmt **, const char **))
                      dlsym(L->handle, "sqlite3_prepare_v2");
    L->prepare_v3   = (int (*)(sqlite3 *, const char *, int, unsigned int, sqlite3_stmt **, const char **))
                      dlsym(L->handle, "sqlite3_prepare_v3");
    L->bind_int64   = (int (*)(sqlite3_stmt *, int, long long))
                      dlsym(L->handle, "sqlite3_bind_int64");
    L->bind_text    = (int (*)(sqlite3_stmt *, int, const char *, int, void (*)(void *)))
                      dlsym(L->handle, "sqlite3_bind_text");
    L->column_int64 = (long long (*)(sqlite3_stmt *, int))
                      dlsym(L->handle, "sqlite3_column_int64");
    L->sql          = (const char *(*)(sqlite3_stmt *))dlsym(L->handle, "sqlite3_sql");
    L->column_name  = (const char *(*)(sqlite3_stmt *, int))dlsym(L->handle, "sqlite3_column_name");
    // (v4) 삭제 메시지 [삭제됨] 표시용 — GRDBSQLCipher/SQLCipher 모두 구현 심볼을 내보낸다.
    L->column_text  = (const char *(*)(sqlite3_stmt *, int))dlsym(L->handle, "sqlite3_column_text");
    L->column_bytes = (int (*)(sqlite3_stmt *, int))dlsym(L->handle, "sqlite3_column_bytes");
    L->column_count = (int (*)(sqlite3_stmt *))dlsym(L->handle, "sqlite3_column_count");
    // (v15) UPDATE 훅: 같은 db 핸들에서 원본 prepare_v2 로 SELECT chatId, serverLogId ... WHERE ID=? 조회
    L->db_handle    = (sqlite3 *(*)(sqlite3_stmt *))dlsym(L->handle, "sqlite3_db_handle");
    L->step         = (int (*)(sqlite3_stmt *))dlsym(L->handle, "sqlite3_step");
    L->finalize     = (int (*)(sqlite3_stmt *))dlsym(L->handle, "sqlite3_finalize");
    return (L->prepare_v2 || L->prepare_v3) && L->column_int64 && L->sql && L->column_name;
}

// (final-fast) 한 lane 의 sqlite3_* 슬롯을 이미지 1회 순회로 전부 리바인딩한다.
//   L->prepare_v2/prepare_v3 같은 필드에는 dlsym 이 준 주소가 들어 있어 비교에 쓴 뒤,
//   실제 슬롯에서 캡처한 원본 주소(없으면 그대로)로 되돌려 둔다(이전 구현과 동일).
static void vn_lane_rebind(vn_lane *L, const struct mach_header_64 *mh,
                           void *hookPrepare, void *hookV2, void *hookV3,
                           void *hookBind, void *hookColumn,
                           void *hookText, void *hookBytes, void *hookBindText) {
    if (!L || !mh) return;
    vn_rebind_spec specs[VN_REBIND_MAX_SPECS];
    int nSpec = 0;
    void *capPrepare = NULL, *capPrepareV2 = NULL, *capPrepareV3 = NULL;
    void *capBind = NULL, *capBindText = NULL, *capColumn = NULL, *capText = NULL, *capBytes = NULL;

#define VN_RB_ADD(symStr, field, hookIMP, capVar) do { \
        if (L->field) { \
            vn_rebind_spec *sp = &specs[nSpec++]; \
            sp->symName = symStr; \
            sp->replacement = (void *)(hookIMP); \
            sp->realHint = (void *)(L->field); \
            sp->realOut = &(capVar); \
        } \
    } while (0)

    VN_RB_ADD("sqlite3_prepare_v2",   prepare_v2,   hookV2,      capPrepareV2);
    VN_RB_ADD("sqlite3_prepare_v3",   prepare_v3,   hookV3,      capPrepareV3);
    VN_RB_ADD("sqlite3_prepare",      prepare,      hookPrepare, capPrepare);
    VN_RB_ADD("sqlite3_bind_int64",   bind_int64,   hookBind,    capBind);
    VN_RB_ADD("sqlite3_bind_text",    bind_text,    hookBindText, capBindText);
    VN_RB_ADD("sqlite3_column_int64", column_int64, hookColumn,  capColumn);
    VN_RB_ADD("sqlite3_column_text",  column_text,  hookText,    capText);
    VN_RB_ADD("sqlite3_column_bytes", column_bytes, hookBytes,   capBytes);
#undef VN_RB_ADD

    if (nSpec <= 0) return;   // 이 lane 에 훅할 심볼이 하나도 없으면 스캔 자체를 건너뛴다
    vn_rebind_image_batch(mh, specs, nSpec, L->libName);

    if (capPrepareV2) L->prepare_v2 = (int (*)(sqlite3 *, const char *, int, sqlite3_stmt **, const char **))capPrepareV2;
    if (capPrepareV3) L->prepare_v3 = (int (*)(sqlite3 *, const char *, int, unsigned int,
                                                sqlite3_stmt **, const char **))capPrepareV3;
    if (capPrepare)   L->prepare    = (int (*)(sqlite3 *, const char *, int, sqlite3_stmt **, const char **))capPrepare;
    if (capBind)      L->bind_int64 = (int (*)(sqlite3_stmt *, int, long long))capBind;
    if (capBindText)  L->bind_text  = (int (*)(sqlite3_stmt *, int, const char *, int, void (*)(void *)))capBindText;
    if (capColumn)    L->column_int64 = (long long (*)(sqlite3_stmt *, int))capColumn;
    if (capText)      L->column_text  = (const char *(*)(sqlite3_stmt *, int))capText;
    if (capBytes)     L->column_bytes = (int (*)(sqlite3_stmt *, int))capBytes;
}

// (v4) 시작 최적화: 이미지 전체를 무겁게 훑지 않고
//   · 이름 목록은 한 번만 훑어 GRDB.framework / GRDBSQLCipher / SQLCipher / 본문 바이너리만 기록하고
//   · GOT 리바인딩은 호출자 이미지 2개(GRDB.framework/GRDB, 본문 바이너리)만 검사한다.
//   · 시작 경로에서는 NSLog 를 찍지 않는다(요약은 메인큐에서 한 번).
static void VNInstallSQLHooks(void) {
    uint32_t total = _dyld_image_count();
    const char *pathGRDBSQLCipher = NULL;   // GRDB 가 쓰는 SQLite (실제 구현은 SQLCipher 재수출)
    const char *pathSQLCipher = NULL;       // 앱 본문이 쓰는 SQLite
    const struct mach_header *hdrGRDB = NULL;
    const struct mach_header *hdrMain = (total > 0) ? _dyld_get_image_header(0) : NULL;

    for (uint32_t i = 0; i < total; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) continue;
        if (vn_ends_with(name, "/GRDBSQLCipher.framework/GRDBSQLCipher")) {
            pathGRDBSQLCipher = name;
        } else if (vn_ends_with(name, "/GRDB.framework/GRDB")) {
            hdrGRDB = _dyld_get_image_header(i);
        } else if (vn_ends_with(name, "/SQLCipher.framework/SQLCipher")) {
            pathSQLCipher = name;
        }
        if (pathGRDBSQLCipher && pathSQLCipher && hdrGRDB) break;
    }
    if (!hdrMain) hdrMain = _dyld_get_image_header(0);

    BOOL okGRDB = (hdrGRDB && pathGRDBSQLCipher) ? vn_lane_load(&vnLaneGRDB, pathGRDBSQLCipher) : NO;
    BOOL okMain = pathSQLCipher ? vn_lane_load(&vnLaneMain, pathSQLCipher) : NO;
    vnLaneGRDBReady = okGRDB;
    vnLaneMainReady = okMain;

    if (okGRDB && hdrGRDB && hdrGRDB->magic == MH_MAGIC_64) {
        vn_lane_rebind(&vnLaneGRDB, (const struct mach_header_64 *)hdrGRDB,
                       (void *)vn_grdb_prepare, (void *)vn_grdb_prepare_v2,
                       (void *)vn_grdb_prepare_v3, (void *)vn_grdb_bind_int64,
                       (void *)vn_grdb_column_int64,
                       (void *)vn_grdb_column_text, (void *)vn_grdb_column_bytes,
                       (void *)vn_grdb_bind_text);
    }
    if (okMain && hdrMain && hdrMain->magic == MH_MAGIC_64) {
        vn_lane_rebind(&vnLaneMain, (const struct mach_header_64 *)hdrMain,
                       (void *)vn_main_prepare, (void *)vn_main_prepare_v2,
                       (void *)vn_main_prepare_v3, (void *)vn_main_bind_int64,
                       (void *)vn_main_column_int64,
                       (void *)vn_main_column_text, (void *)vn_main_column_bytes,
                       (void *)vn_main_bind_text);
    }
}

#pragma mark - 2-c) 미디어(사진·동영상) 말풍선 [삭제됨] 배지 (v6)

// 26.11.0 바이너리 실측 근거:
//   · UserMessageCellView.message  : ivar offset 224 (8B, ChatMessage*) — MediaMessageCellView 가 상속
//       체인: Photo/Movie/Collage/AudioMessageCellView > MediaMessageCellView > UserMessageCellView > UIView
//   · ChatMessage.record           : ivar offset 40, 16B — 첫 8바이트가 레코드 객체 포인터
//       (디스어셈블리 실측: getter 0x104ba4f8c 가 [self+40] 에서 ldp x0,x19 로 16B 를 읽고
//        x0 을 swift_unknownObjectRetain 후 (x0,x1) 로 반환. .cxx_destruct 0x104baf194 는
//        [x19+40] 을 swift_unknownObjectRelease. 따라서 offset 40 의 첫 워드가 객체 포인터)
//   · MessageRecord / OpenChatMessageRecord : chatID offset 40, serverLogID offset 72
//       (Optional<Int64> — 값은 각 ivar offset 의 첫 8바이트, 나머지는 태그)
//   · SQL 쪽에서 삭제 비트(0x4000) + 비텍스트 행의 (chatId, serverLogId) 를 이미 기록했으므로
//     셀에서는 ChatMessage → record → (chatID, serverLogID) 로 vn_media_contains 만 확인한다.
//   · 오프셋은 하드코딩하지 않고 런타임 class_getInstanceVariable / ivar_getOffset 으로 읽는다.
#define VN_MEDIA_BADGE_TAG 919191

static char kVNMediaBadgeKey;
static int vnMediaBadgeShown = 0;

static Ivar VNClassIvar(Class cls, const char *name) {
    for (Class c = cls; c; c = class_getSuperclass(c)) {
        Ivar iv = class_getInstanceVariable(c, name);
        if (iv) return iv;
    }
    return NULL;
}

// (v9) 포인터 ivar 안전 읽기 — 정렬(8바이트)·주소 범위 가드를 통과한 경우에만 반환한다.
static BOOL VNPtrPlausible(const void *p) {
    if (!p) return NO;
    uintptr_t u = (uintptr_t)p;
    if ((u & 7) != 0) return NO;
    if (u < 0x100000000ULL || u > 0x00007FFFFFFFF000ULL) return NO;
    return YES;
}

static id VNIvarObject(id obj, const char *name) {
    if (!obj || !name) return nil;
    Class cls = object_getClass(obj);
    if (!cls) return nil;
    Ivar iv = VNClassIvar(cls, name);
    if (!iv) return nil;
    ptrdiff_t off = ivar_getOffset(iv);
    if (off < 0 || off > (1 << 20)) return nil;
    char *slot = (char *)(__bridge void *)obj + off;
    if (((uintptr_t)slot & (sizeof(void *) - 1)) != 0) return nil;   // 포인터 정렬 가드
    void *v = NULL;
    memcpy(&v, slot, sizeof(v));
    if (!v || !VNPtrPlausible(v)) return nil;
    return (__bridge id)v;
}

// (v9) ChatBubbleCell(26.11.1 신규 제네릭 셀) → coordinator → chatSubmenuHandler → message.
//   hidetalk F12 가 26.11.0 실기기에서 검증한 경로와 동일한 필드 이름 기반 접근.
//   실측: _TtC9KakaoTalk29TalkChatBubbleCellCoordinator.chatSubmenuHandler @16,
//         _TtC9KakaoTalk33ChatMessageCellViewSubmenuHandler.message @8.
//   이 함수는 텍스트/사진/동영상 모두의 ChatMessage 를 돌려주므로,
//   호출자는 VNMediaRecordFromMessage → vn_media_contains(미디어 행 전용) 로만 배지를 띄운다.
static id VNCellBubbleMessage(UITableViewCell *cell) {
    if (!cell) return nil;
    id coord = VNIvarObject(cell, "coordinator");
    if (!coord) return nil;
    id handler = VNIvarObject(coord, "chatSubmenuHandler");
    if (!handler) return nil;
    return VNIvarObject(handler, "message");
}

// 셀 안의 미디어 말풍선 뷰(MediaMessageCellView) 를 너비 우선으로 찾는다.
static UIView *VNFindMediaCellView(UIView *root) {
    Class mediaCls = NSClassFromString(@"_TtC9KakaoTalk20MediaMessageCellView");
    if (!mediaCls || !root) return nil;
    UIView *queue[192];
    int tail = 0;
    queue[tail++] = root;
    for (int head = 0; head < tail && head < 192; head++) {
        UIView *v = queue[head];
        if ([v isKindOfClass:mediaCls]) return v;
        NSArray<UIView *> *subs = v.subviews;
        NSUInteger n = subs.count;
        if (n > 32) n = 32;
        for (NSUInteger i = 0; i < n && tail < 192; i++) queue[tail++] = subs[i];
    }
    return nil;
}

// ChatMessage(또는 그 서브클래스 PhotoMessage/MovieMessage/TextMessage) → record
// (MessageRecord/OpenChatMessageRecord) → (chatID, serverLogID).
// 포인터·클래스·이름 가드를 모두 통과할 때만 YES.
// (v7) message 객체의 leaf 클래스는 _TtC11TalkAppBase12PhotoMessage / MovieMessage / TextMessage 처럼
//      ChatMessage 의 서브클래스이고 이름에 "ChatMessage" 가 없다 → 상속 체인 전체에서 확인한다.
// (v9) VNMediaCellRecord(뷰에서 message ivar 를 직접 읽음)를 메시지 객체를 받는 함수로 분리 —
//      ChatBubbleCell.coordinator 경로(VNCellBubbleMessage)로 꺼낸 메시지도 같은 검증을 통과시킨다.
//      실패 원인은 outWhy(진단 로그용)로 돌려준다.
static BOOL VNMediaRecordFromMessage(id msg, long long *outChat, long long *outLog, int *outKind,
                                     NSString **outWhy) {
    if (outWhy) *outWhy = nil;
    if (!msg || !outChat || !outLog || !outKind) { if (outWhy) *outWhy = @"bad args"; return NO; }
    void *msgPtr = (__bridge void *)msg;
    if (!VNPtrPlausible(msgPtr)) { if (outWhy) *outWhy = [NSString stringWithFormat:@"message ptr bad %p", msgPtr]; return NO; }
    Class msgCls = object_getClass(msg);
    if (!msgCls) { if (outWhy) *outWhy = @"msg class nil"; return NO; }
    BOOL isChatMessage = NO;
    for (Class c = msgCls; c; c = class_getSuperclass(c)) {
        const char *cn = class_getName(c);
        if (cn && strstr(cn, "ChatMessage")) { isChatMessage = YES; break; }
    }
    if (!isChatMessage) { if (outWhy) *outWhy = [NSString stringWithFormat:@"msg cls %@", NSStringFromClass(msgCls)]; return NO; }
    Ivar recIv = VNClassIvar(msgCls, "record");
    if (!recIv) { if (outWhy) *outWhy = [NSString stringWithFormat:@"no record ivar (%@)", NSStringFromClass(msgCls)]; return NO; }
    void *recPtr = NULL;
    memcpy(&recPtr, (char *)msgPtr + ivar_getOffset(recIv), sizeof(recPtr));
    if (!recPtr) { if (outWhy) *outWhy = [NSString stringWithFormat:@"record nil (%@)", NSStringFromClass(msgCls)]; return NO; }
    if (!VNPtrPlausible(recPtr)) { if (outWhy) *outWhy = [NSString stringWithFormat:@"record ptr bad %p", recPtr]; return NO; }
    Class recCls = object_getClass((__bridge id)recPtr);
    const char *recName = recCls ? class_getName(recCls) : NULL;
    if (!recName || !strstr(recName, "MessageRecord")) { if (outWhy) *outWhy = [NSString stringWithFormat:@"rec cls %@", recCls ? NSStringFromClass(recCls) : @"nil"]; return NO; }
    Ivar logIv = VNClassIvar(recCls, "serverLogID");
    if (!logIv) { if (outWhy) *outWhy = [NSString stringWithFormat:@"no serverLogID (%@)", NSStringFromClass(recCls)]; return NO; }
    Ivar chatIv = VNClassIvar(recCls, "chatID");
    long long log = 0, chat = 0;
    memcpy(&log, (char *)recPtr + ivar_getOffset(logIv), sizeof(log));
    if (chatIv) memcpy(&chat, (char *)recPtr + ivar_getOffset(chatIv), sizeof(chat));
    if (log <= 0) { if (outWhy) *outWhy = [NSString stringWithFormat:@"serverLogID %lld (%@)", log, NSStringFromClass(recCls)]; return NO; }
    *outLog = log;
    *outChat = chat > 0 ? chat : 0;
    *outKind = (strstr(recName, "OpenChatMessageRecord") != NULL) ? 1 : 0;
    return YES;
}

// CGRectIsEmpty / CGRectZero 등 외부 심볼은 링크하지 않고(CoreGraphics 미연결) 직접 계산한다.
static inline BOOL VNRectEmpty(CGRect r) {
    return (r.size.width <= 0.0 || r.size.height <= 0.0);
}

// (v13) contentView 안에서 보이는(자신·상위 모두 hidden/alpha 아님) 뷰인지.
static BOOL VNMediaBadgeVisibleIn(UIView *v, UIView *container) {
    if (!v || !container) return NO;
    for (UIView *p = v; p && p != container; p = p.superview) {
        if (p.hidden || p.alpha <= 0.01) return NO;
    }
    return YES;
}

// (v13) 대상 뷰: contentView 서브트리(최대 depth 5)에서 width>40 && height>40 이고 hidden 이 아닌
//   가장 큰 UIImageView (또는 PhotoMessageCellView / MovieMessageCellView / MediaMessageCellView).
static UIView *VNMediaBadgeFindTarget(UIView *container) {
    if (!container) return nil;
    UIView *queue[256];
    int depth[256];
    int tail = 0;
    queue[tail] = container; depth[tail] = 0; tail++;
    UIView *best = nil;
    CGFloat bestArea = 0.0;
    for (int head = 0; head < tail && head < 256; head++) {
        UIView *v = queue[head];
        int d = depth[head];
        if (v != container && v.bounds.size.width > 40.0 && v.bounds.size.height > 40.0
            && VNMediaBadgeVisibleIn(v, container)) {
            BOOL cand = [v isKindOfClass:[UIImageView class]];
            if (!cand) {
                NSString *cn = NSStringFromClass([v class]) ?: @"";
                if ([cn containsString:@"PhotoMessageCellView"] ||
                    [cn containsString:@"MovieMessageCellView"] ||
                    [cn containsString:@"MediaMessageCellView"]) cand = YES;
            }
            if (cand) {
                CGFloat area = v.bounds.size.width * v.bounds.size.height;
                if (area > bestArea) { bestArea = area; best = v; }
            }
        }
        if (d < 5) {
            NSArray<UIView *> *subs = v.subviews;
            NSUInteger n = subs.count;
            if (n > 32) n = 32;
            for (NSUInteger i = 0; i < n && tail < 256; i++) {
                queue[tail] = subs[i];
                depth[tail] = d + 1;
                tail++;
            }
        }
    }
    return best;
}

// (v14) 셀/컨테이너 트리에서 보낸(SentBubbleCell)·받은(ReceivedBubbleCell) 말풍선 여부 판별.
static BOOL VNMediaBadgeIsSent(UITableViewCell *cell, UIView *container) {
    NSString *cn = cell ? (NSStringFromClass([cell class]) ?: @"") : @"";
    if ([cn containsString:@"Sent"]) return YES;
    if ([cn containsString:@"Received"]) return NO;
    if (cell) {
        id coord = VNIvarObject(cell, "coordinator");
        if (coord) {
            NSString *ccn = NSStringFromClass([coord class]) ?: @"";
            if ([ccn containsString:@"Sent"]) return YES;
            if ([ccn containsString:@"Received"]) return NO;
        }
    }
    if (container) {
        UIView *queue[128];
        int tail = 0;
        queue[tail++] = container;
        for (int head = 0; head < tail && head < 128; head++) {
            UIView *v = queue[head];
            NSString *vcn = NSStringFromClass([v class]) ?: @"";
            if ([vcn containsString:@"SentBubble"]) return YES;
            if ([vcn containsString:@"ReceivedBubble"]) return NO;
            NSArray<UIView *> *subs = v.subviews;
            NSUInteger n = subs.count;
            if (n > 24) n = 24;
            for (NSUInteger i = 0; i < n && tail < 128; i++) queue[tail++] = subs[i];
        }
    }
    return NO;   // 기본은 받은 메시지 취급
}

// (v14) container 서브뷰 트리에서 시간·읽음표시가 들어있는 ChatBubble.BubbleStatusStackView 찾기.
//   bounds.size.width > 10 && bounds.size.height > 8 && hidden == NO 인 첫 뷰.
static UIView *VNMediaBadgeFindStatusView(UIView *container) {
    if (!container) return nil;
    UIView *queue[256];
    int tail = 0;
    queue[tail++] = container;
    for (int head = 0; head < tail && head < 256; head++) {
        UIView *v = queue[head];
        NSString *cn = NSStringFromClass([v class]) ?: @"";
        if ([cn containsString:@"BubbleStatusStackView"] &&
            v.bounds.size.width > 10.0 && v.bounds.size.height > 8.0 && !v.hidden) {
            return v;
        }
        NSArray<UIView *> *subs = v.subviews;
        NSUInteger n = subs.count;
        if (n > 24) n = 24;
        for (NSUInteger i = 0; i < n && tail < 256; i++) queue[tail++] = subs[i];
    }
    return nil;
}

// (v22 / 1.2) 텍스트 말풍선(시간 생략, hasStatus == NO)의 실제 말풍선 영역 찾기 — 26.11.1 바이너리 실측 클래스 구조.
//   실측(26.11.1):
//     _TtC10ChatBubble19BubbleContainerView : UIView            — ivar bubbleView@8, contentView@16
//     _TtC10ChatBubble30AutolayoutBubbleBackgroundView : _TtC10ChatBubble20BubbleBackgroundView : UIView
//     _TtC10ChatBubble24FeedBubbleBackgroundView : UIImageView
//     _TtC10ChatBubble12ChatTextView : UIView                    — ivar $__lazy_storage_$_textLabel@64
//     _TtC9KakaoTalk15TextMessageView : UIView                   — ivar textLabel@24
//   우선순위:
//     ① BubbleContainerView 의 bubbleView ivar 프레임(없으면 자기 자신)
//     ② AutolayoutBubbleBackgroundView > BubbleBackgroundView > FeedBubbleBackgroundView
//        (hidden == NO && alpha > 0.01 && w > 20 && h > 16 && w <= cw * 0.90)
//     ③ ChatTextView / TextMessageView 의 textLabel(또는 내부 보이는 비-배지 UILabel 합집합) + 좌우 12pt 패딩
//     ④ 컨테이너 안 보이는 비-배지·비-시간·비-프로필 콘텐츠(UILabel/UIImageView/ChatTextView) 합집합 bounding box
//   탐색 제한 완화: BFS queue 1024 · depth 16 · 자식 상한 64. 중간 부모 폭이 0이어도 자식 탐색은 계속한다.
//   고정 cw - 72.0 폴백은 제거했다(말풍선 앞글자를 덮던 위치).
static BOOL VNMediaBadgeClassNamed(UIView *v, const char *name) {
    if (!v || !name) return NO;
    Class c = object_getClass(v);
    const char *cn = c ? class_getName(c) : NULL;
    return cn && strcmp(cn, name) == 0;
}

// 상태(시간·읽음) 스택 · 프로필/아바타/썸네일 내부 · 배지 자신은 콘텐츠 후보에서 제외한다.
static BOOL VNMediaBadgeAncestorExcluded(UIView *v, UIView *container) {
    for (UIView *p = v; p && p != container; p = p.superview) {
        if (p.tag == VN_MEDIA_BADGE_TAG) return YES;
        Class c = object_getClass(p);
        const char *cn = c ? class_getName(c) : NULL;
        if (!cn) continue;
        if (strstr(cn, "BubbleStatus")) return YES;
        if (strstr(cn, "Profile") || strstr(cn, "Avatar") || strstr(cn, "Thumbnail")) return YES;
    }
    return NO;
}

static BOOL VNMediaBadgeRectPlausible(CGRect r, UIView *container, CGFloat cw) {
    if (VNRectEmpty(r)) return NO;
    if (r.size.width <= 20.0 || r.size.height <= 16.0) return NO;
    if (r.size.width > cw * 0.90) return NO;                      // 행 전체 폭이 아닌 실제 말풍선 크기
    if (r.size.height > container.bounds.size.height + 1.0) return NO;
    return YES;
}

static CGRect VNMediaBadgeRectUnion(CGRect a, CGRect b) {
    CGFloat x0 = a.origin.x < b.origin.x ? a.origin.x : b.origin.x;
    CGFloat y0 = a.origin.y < b.origin.y ? a.origin.y : b.origin.y;
    CGFloat ax1 = a.origin.x + a.size.width, bx1 = b.origin.x + b.size.width;
    CGFloat ay1 = a.origin.y + a.size.height, by1 = b.origin.y + b.size.height;
    CGFloat x1 = ax1 > bx1 ? ax1 : bx1;
    CGFloat y1 = ay1 > by1 ? ay1 : by1;
    return CGRectMake(x0, y0, x1 - x0, y1 - y0);
}

// 우선순위 ③ 보조: root 안의 보이는 비-배지 UILabel 들의 합집합(container 좌표).
static BOOL VNMediaBadgeUnionLabelsIn(UIView *root, UIView *container, CGRect *outRect) {
    if (!root || !container || !outRect) return NO;
    UIView *queue[256];
    int depth[256];
    int tail = 0;
    queue[tail] = root; depth[tail] = 0; tail++;
    BOOL any = NO;
    CGRect u = CGRectMake(0.0, 0.0, 0.0, 0.0);
    for (int head = 0; head < tail && head < 256; head++) {
        UIView *v = queue[head];
        int d = depth[head];
        if (v != root && [v isKindOfClass:[UILabel class]]) {
            UILabel *l = (UILabel *)v;
            if (l.tag != VN_MEDIA_BADGE_TAG && l.text.length > 0 && !l.hidden && l.alpha > 0.01 &&
                VNMediaBadgeVisibleIn(l, container)) {
                CGRect r = [l convertRect:l.bounds toView:container];
                if (!VNRectEmpty(r) && r.size.width > 0.5 && r.size.height > 0.5) {
                    if (!any) { u = r; any = YES; }
                    else u = VNMediaBadgeRectUnion(u, r);
                }
            }
        }
        if (d < 12) {
            NSArray<UIView *> *subs = v.subviews;
            NSUInteger n = subs.count;
            if (n > 64) n = 64;
            for (NSUInteger i = 0; i < n && tail < 256; i++) {
                queue[tail] = subs[i];
                depth[tail] = d + 1;
                tail++;
            }
        }
    }
    if (any) *outRect = u;
    return any;
}

static BOOL VNMediaBadgeFindBubbleRect(UIView *container, CGFloat cw, CGRect *outRect) {
    if (!container || cw <= 40.0 || !outRect) return NO;
    UIView *queue[1024];
    int depth[1024];
    int tail = 0;
    queue[tail] = container; depth[tail] = 0; tail++;

    UIView *bubbleContainer = nil;
    UIView *bgBest = nil;
    int bgBestRank = 0;
    CGFloat bgBestArea = 0.0;
    UIView *chatTextView = nil;
    UIView *textMessageView = nil;
    BOOL contentAny = NO;
    CGRect contentUnion = CGRectMake(0.0, 0.0, 0.0, 0.0);

    for (int head = 0; head < tail && head < 1024; head++) {
        UIView *v = queue[head];
        int d = depth[head];
        if (v != container) {
            Class vc = object_getClass(v);
            const char *cn = vc ? class_getName(vc) : NULL;
            if (cn) {
                // ① BubbleContainerView (보이는 첫 번째)
                if (!bubbleContainer && strcmp(cn, "_TtC10ChatBubble19BubbleContainerView") == 0 &&
                    VNMediaBadgeVisibleIn(v, container)) {
                    bubbleContainer = v;
                }
                // ② 말풍선 배경 뷰 — Autolayout(3) > BubbleBackground(2) > FeedBubble(1)
                int rank = 0;
                if (strcmp(cn, "_TtC10ChatBubble30AutolayoutBubbleBackgroundView") == 0) rank = 3;
                else if (strcmp(cn, "_TtC10ChatBubble20BubbleBackgroundView") == 0) rank = 2;
                else if (strcmp(cn, "_TtC10ChatBubble24FeedBubbleBackgroundView") == 0) rank = 1;
                if (rank > 0 && !v.hidden && v.alpha > 0.01 && VNMediaBadgeVisibleIn(v, container)) {
                    CGRect r = [v convertRect:v.bounds toView:container];
                    if (!VNRectEmpty(r) && r.size.width > 20.0 && r.size.height > 16.0 &&
                        r.size.width <= cw * 0.90 && r.size.height <= container.bounds.size.height + 1.0) {
                        CGFloat area = r.size.width * r.size.height;
                        if (rank > bgBestRank || (rank == bgBestRank && area > bgBestArea)) {
                            bgBest = v; bgBestRank = rank; bgBestArea = area;
                        }
                    }
                }
                // ③ ChatTextView / TextMessageView
                if (!chatTextView && strcmp(cn, "_TtC10ChatBubble12ChatTextView") == 0 &&
                    VNMediaBadgeVisibleIn(v, container)) {
                    chatTextView = v;
                }
                if (!textMessageView && strcmp(cn, "_TtC9KakaoTalk15TextMessageView") == 0 &&
                    VNMediaBadgeVisibleIn(v, container)) {
                    textMessageView = v;
                }
            }
            // ④ 최종 폴백용 콘텐츠 합집합 — 보이는 비-배지·비-시간·비-프로필 UILabel / UIImageView / ChatTextView
            if (VNMediaBadgeVisibleIn(v, container) && v.tag != VN_MEDIA_BADGE_TAG &&
                !VNMediaBadgeAncestorExcluded(v, container)) {
                BOOL isTextLabel = [v isKindOfClass:[UILabel class]] && ((UILabel *)v).text.length > 0;
                BOOL isImageView = [v isKindOfClass:[UIImageView class]];
                BOOL isChatText = VNMediaBadgeClassNamed(v, "_TtC10ChatBubble12ChatTextView");
                if (isTextLabel || isImageView || isChatText) {
                    CGRect r = [v convertRect:v.bounds toView:container];
                    if (!VNRectEmpty(r) && r.size.width > 0.5 && r.size.height > 0.5) {
                        if (!contentAny) { contentUnion = r; contentAny = YES; }
                        else contentUnion = VNMediaBadgeRectUnion(contentUnion, r);
                    }
                }
            }
        }
        if (d < 16) {
            NSArray<UIView *> *subs = v.subviews;
            NSUInteger n = subs.count;
            if (n > 64) n = 64;
            for (NSUInteger i = 0; i < n && tail < 1024; i++) {
                queue[tail] = subs[i];
                depth[tail] = d + 1;
                tail++;
            }
        }
    }

    // ① BubbleContainerView.bubbleView ivar 프레임 (또는 자기 자신)
    if (bubbleContainer) {
        UIView *bv = VNIvarObject(bubbleContainer, "bubbleView");
        if (bv && [bv isKindOfClass:[UIView class]] && [bv isDescendantOfView:container] &&
            VNMediaBadgeVisibleIn(bv, container)) {
            CGRect r = [bv convertRect:bv.bounds toView:container];
            if (VNMediaBadgeRectPlausible(r, container, cw)) { *outRect = r; return YES; }
        }
        if (VNMediaBadgeVisibleIn(bubbleContainer, container)) {
            CGRect r = [bubbleContainer convertRect:bubbleContainer.bounds toView:container];
            if (VNMediaBadgeRectPlausible(r, container, cw)) { *outRect = r; return YES; }
        }
    }
    // ② 말풍선 배경 뷰
    if (bgBest) {
        CGRect r = [bgBest convertRect:bgBest.bounds toView:container];
        if (VNMediaBadgeRectPlausible(r, container, cw)) { *outRect = r; return YES; }
    }
    // ③ ChatTextView / TextMessageView 의 textLabel (또는 내부 라벨 합집합) + 좌우 12pt 패딩
    UIView *tv = chatTextView ? chatTextView : textMessageView;
    if (tv) {
        UIView *label = nil;
        if (chatTextView) label = VNIvarObject(chatTextView, "$__lazy_storage_$_textLabel");
        if (!label && textMessageView) label = VNIvarObject(textMessageView, "textLabel");
        CGRect r = CGRectMake(0.0, 0.0, 0.0, 0.0);
        BOOL ok = NO;
        if (label && [label isKindOfClass:[UILabel class]] && [label isDescendantOfView:container] &&
            VNMediaBadgeVisibleIn(label, container)) {
            CGRect lr = [label convertRect:label.bounds toView:container];
            if (!VNRectEmpty(lr) && lr.size.width > 0.5 && lr.size.height > 0.5) { r = lr; ok = YES; }
        }
        if (!ok) ok = VNMediaBadgeUnionLabelsIn(tv, container, &r);
        if (!ok) {
            CGRect tr = [tv convertRect:tv.bounds toView:container];
            if (!VNRectEmpty(tr) && tr.size.width > 0.5 && tr.size.height > 0.5) { r = tr; ok = YES; }
        }
        if (ok) {
            // 말풍선 안쪽 여백 보정 — 좌우 12pt 를 바깥쪽으로 넓히는 방향으로만 패딩한다.
            r.origin.x -= 12.0;
            r.size.width += 24.0;
            if (r.origin.x < 0.0) { r.size.width += r.origin.x; r.origin.x = 0.0; }
            if (r.origin.x + r.size.width > cw) r.size.width = cw - r.origin.x;
            if (r.size.width > 0.5) { *outRect = r; return YES; }
        }
    }
    // ④ 보이는 비-배지·비-시간·비-프로필 콘텐츠 전체 bounding box (최종 안전 폴백)
    if (contentAny && contentUnion.size.width > 0.5 && contentUnion.size.height > 0.5) {
        *outRect = contentUnion;
        return YES;
    }
    return NO;
}

// (v13/v22) targetRect 계산: ① mv(MediaMessageCellView) bounds>20 → convertRect
//   ② (v22) 26.11.1 실측 ChatBubble 클래스 구조(BubbleContainerView.bubbleView → BubbleBackgroundView →
//           ChatTextView/TextMessageView + 좌우 12pt → 콘텐츠 bounding box)로 찾은 말풍선 영역
//   ③ 큰 UIImageView/미디어 뷰 (구조 유지)
//   ④ 못 찾으면 zero rect — VNMediaBadgePlace 가 가장자리 안전 위치로 보낸다(cw - 72.0 고정 폴백 제거).
static CGRect VNMediaBadgeTargetRect(UITableViewCell *cell, UIView *container, UIView *mv, BOOL sent) {
    (void)cell; (void)sent;
    CGRect target = CGRectMake(0.0, 0.0, 0.0, 0.0);
    BOOL found = NO;
    if (mv && [mv isDescendantOfView:container] && mv.bounds.size.width > 20.0 && mv.bounds.size.height > 20.0) {
        CGRect r = [mv convertRect:mv.bounds toView:container];
        if (!VNRectEmpty(r) && r.size.width >= 20.0 && r.size.height >= 20.0) { target = r; found = YES; }
    }
    if (!found) {
        // (v22) 26.11.1 실측 클래스 기반 말풍선 영역(우선순위 ①②③④ 포함).
        if (VNMediaBadgeFindBubbleRect(container, container.bounds.size.width, &target)) found = YES;
    }
    if (!found) {
        UIView *t = VNMediaBadgeFindTarget(container);
        if (t) {
            CGRect r = [t convertRect:t.bounds toView:container];
            if (!VNRectEmpty(r) && r.size.width >= 20.0 && r.size.height >= 20.0) { target = r; found = YES; }
        }
    }
    if (!found) target = CGRectMake(0.0, 0.0, 0.0, 0.0);
    return target;
}

// (v14) frame 기반 배지 배치 — 시간(BubbleStatusStackView) 바로 위 3pt.
//   · statusRect 있음: bh=18, bw=50, y = statusRect.y - bh - 3
//       받은: x = statusRect.x (시간 왼쪽 끝 맞춤, x+bw > width-4 → width-bw-4)
//       보낸: x = statusRect.maxX - bw (시간 오른쪽 끝 맞춤, x<4 → 4)
//   · statusRect 없음(폴백): 받은 x = target.maxX + 6, 보낸 x = target.x - bw - 6
//       y = target.maxY - bh - 2 ((v22) 말풍선 하단 정렬 — 이전 maxY - 38 은 짧은 말풍선에서 위로 붙었다)
//   · 화면 밖 클램프: x>=4, x+bw<=width-4, y>=2, y+bh<=height-2
static void VNMediaBadgePlace(UITableViewCell *cell, UILabel *badge, UIView *mv) {
    UIView *container = cell ? cell.contentView : nil;
    if (!container || !badge) return;
    if (badge.superview != container) [container addSubview:badge];
    BOOL sent = VNMediaBadgeIsSent(cell, container);
    const CGFloat bw = 50.0, bh = 18.0;
    CGFloat cw = container.bounds.size.width;
    CGFloat ch = container.bounds.size.height;

    UIView *statusView = VNMediaBadgeFindStatusView(container);
    CGRect statusRect = CGRectMake(0.0, 0.0, 0.0, 0.0);
    BOOL hasStatus = NO;
    if (statusView) {
        statusRect = [statusView convertRect:statusView.bounds toView:container];
        if (statusRect.size.width > 1.0 && statusRect.size.height > 1.0) hasStatus = YES;
    }

    CGFloat x = 0.0, y = 0.0;
    if (hasStatus) {
        // 시간이 있는 말풍선: 기존 배치 유지 — 시간(BubbleStatusStackView) 바로 위 3pt.
        y = statusRect.origin.y - bh - 3.0;
        if (sent) {
            x = (statusRect.origin.x + statusRect.size.width) - bw;
            if (x < 4.0) x = 4.0;
        } else {
            x = statusRect.origin.x;
            if (x + bw > cw - 4.0) x = cw - bw - 4.0;
        }
    } else {
        // (v22) 시간이 생략된 말풍선: 26.11.1 실제 말풍선(미디어는 mv, 텍스트는 ChatBubble 클래스) 바깥쪽에 배치.
        //   보낸 말풍선 = target.x - bw - 6 / 받은 말풍선 = target.maxX + 6
        //   y = target.maxY - bh - 2 (말풍선 하단 정렬 — 짧은 말풍선에서도 위로 붙지 않는다)
        CGRect target = VNMediaBadgeTargetRect(cell, container, mv, sent);
        if (VNRectEmpty(target)) {
            // (v22) 콘텐츠를 못 찾은 최후 안전 위치: 보낸 건 왼쪽 가장자리, 받은 건 오른쪽 가장자리 바깥.
            //   예전 cw - 72.0 고정 폴백(말풍선 앞글자를 덮던 위치)으로는 절대 가지 않는다.
            if (sent) x = 4.0;
            else x = cw - bw - 4.0;
            y = ch - bh - 2.0;
        } else {
            if (sent) x = target.origin.x - bw - 6.0;
            else x = target.origin.x + target.size.width + 6.0;
            y = target.origin.y + target.size.height - bh - 2.0;
        }
    }
    if (x < 4.0) x = 4.0;
    if (x + bw > cw - 4.0) x = cw - bw - 4.0;
    if (x < 4.0) x = 4.0;
    if (y < 2.0) y = 2.0;
    if (y + bh > ch - 2.0) y = ch - bh - 2.0;
    if (y < 2.0) y = 2.0;

    badge.frame = CGRectMake(x, y, bw, bh);
    badge.hidden = NO;
    badge.alpha = 1.0;
    badge.layer.zPosition = 9999.0;
    [container bringSubviewToFront:badge];
}

// (v7) 안전 진단 로그 — media view nil 최대 2회 + record fail 최대 4회 = 합계 6회.
static int vnMediaNoViewLogs = 0;
static int vnMediaFailLogs = 0;
static int vnMediaDiagLogs = 0;      // (v9) cell/mv/msg 진단 로그 최대 6회

// 진단용: 셀 트리에서 처음 만난 '...MessageCellView' 클래스 이름(텍스트 말풍선 등 확인용).
static NSString *VNFindMessageCellClassName(UIView *root) {
    if (!root) return nil;
    UIView *queue[128];
    int tail = 0;
    queue[tail++] = root;
    for (int head = 0; head < tail && head < 128; head++) {
        UIView *v = queue[head];
        NSString *cn = NSStringFromClass([v class]);
        if ([cn containsString:@"MessageCellView"]) return cn;
        NSArray<UIView *> *subs = v.subviews;
        NSUInteger n = subs.count;
        if (n > 24) n = 24;
        for (NSUInteger i = 0; i < n && tail < 128; i++) queue[tail++] = subs[i];
    }
    return nil;
}

// (v12) 기존 tag 919191 배지 찾기 — v12 부터 배지는 항상 cell.contentView 에 직접 붙는다.
static UILabel *VNMediaBadgeExistingLabel(UITableViewCell *cell) {
    UIView *cv = cell.contentView;
    if (!cv) return nil;
    for (UIView *v in cv.subviews) {
        if (v.tag == VN_MEDIA_BADGE_TAG) return (UILabel *)v;
    }
    return nil;
}

static void VNMediaBadgeUpdate(UITableViewCell *cell) {
    UIView *mv = VNFindMediaCellView((UIView *)cell);     // 1순위: 기존 MediaMessageCellView 탐색(구조 유지)
    id coord = VNIvarObject(cell, "coordinator");         // (v11) 진단용 — 같은 체인을 따로 읽는다(읽기 전용)
    id handler = coord ? VNIvarObject(coord, "chatSubmenuHandler") : nil;
    id msg = handler ? VNIvarObject(handler, "message") : VNCellBubbleMessage(cell);   // 1순위: ChatBubbleCell.coordinator → chatSubmenuHandler → message
    if (!msg && mv) msg = VNIvarObject(mv, "message");    // 폴백: MediaMessageCellView.message (구버전 구조)
    if (vnMediaDiagLogs < 6) {
        vnMediaDiagLogs++;
        VNLog(@"[Vanish][badge] cell %@ mv %@ msg %@", NSStringFromClass([cell class]),
              mv ? NSStringFromClass([mv class]) : @"nil",
              msg ? NSStringFromClass(object_getClass(msg)) : @"nil");
    }
    UILabel *oldBadge = VNMediaBadgeExistingLabel(cell);
    long long chat = 0, log = 0;
    int kind = 0;
    NSString *why = nil;
    BOOL recOK = NO;
    BOOL hit = NO;
    if (msg) {
        recOK = VNMediaRecordFromMessage(msg, &chat, &log, &kind, &why);
        if (!recOK && vnMediaFailLogs < 4) {
            vnMediaFailLogs++;
            VNLog(@"[Vanish][badge] record fail — %@ (msg %@)", why ?: @"?", NSStringFromClass(object_getClass(msg)));
        }
        // VNCellBubbleMessage 는 텍스트 말풍선의 메시지도 돌려준다 → 미디어 행 레지스트리에 있을 때만 표시.
        hit = recOK && vn_media_contains(chat, log, kind);
    }
    if (!msg) {
        if (oldBadge) oldBadge.hidden = YES;
        objc_setAssociatedObject(cell, &kVNMediaBadgeKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (vnMediaNoViewLogs < 2) {
            vnMediaNoViewLogs++;
            VNLog(@"[Vanish][badge] media view nil — cell %@ (bubble %@)",
                  NSStringFromClass([cell class]), VNFindMessageCellClassName((UIView *)cell) ?: @"none");
        }
        return;
    }
    if (!hit) {
        if (oldBadge) oldBadge.hidden = YES;     // 셀 재사용: 다른 메시지에 잘못 뜨지 않도록 즉시 숨김
        objc_setAssociatedObject(cell, &kVNMediaBadgeKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    UIView *container = cell.contentView;
    if (!container) return;

    // (v13) frame 기반 배지 — Auto Layout 제약을 쓰지 않고 translatesAutoresizingMaskIntoConstraints = YES 로
    //   willDisplayCell 시점에 즉시 1회 배치하고, 레이아웃 패스가 끝난 다음 메인큐 틱에 한 번 더 좌표를 잡는다.
    UILabel *badge = oldBadge;
    if (!badge) {
        badge = [[UILabel alloc] initWithFrame:CGRectMake(0.0, 0.0, 50.0, 18.0)];
        badge.text = @" [삭제됨] ";
        badge.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightBold];
        badge.textColor = [UIColor whiteColor];
        badge.backgroundColor = [UIColor colorWithRed:0.86 green:0.14 blue:0.14 alpha:0.92];
        badge.textAlignment = NSTextAlignmentCenter;
        badge.adjustsFontSizeToFitWidth = YES;
        badge.minimumScaleFactor = 0.7;
        badge.layer.cornerRadius = 5.0;
        badge.layer.masksToBounds = YES;
        badge.layer.zPosition = 9999.0;
        badge.userInteractionEnabled = NO;
        badge.tag = VN_MEDIA_BADGE_TAG;
        badge.isAccessibilityElement = YES;
        badge.accessibilityLabel = @"삭제된 메시지";
        badge.translatesAutoresizingMaskIntoConstraints = YES;
        badge.hidden = YES;
        [container addSubview:badge];
    }
    // (v13) 셀 재사용 대비: 이 셀에 현재 그릴 logID 를 associated object 로 기록.
    objc_setAssociatedObject(cell, &kVNMediaBadgeKey, @(log), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    VNMediaBadgePlace(cell, badge, mv);

    int n = __atomic_fetch_add(&vnMediaBadgeShown, 1, __ATOMIC_RELAXED);
    if (n < 6) VNLog(@"[Vanish][badge] media badge shown (kind %d, chat %lld, log %lld, frame badge)", kind, chat, log);

    // (v13) 레이아웃 패스 이후 한 번 더 — 셀 재사용으로 logID 가 바뀌었으면 무시.
    UITableViewCell *keepCell = cell;
    long long expectLog = log;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!keepCell) return;
        id cur = objc_getAssociatedObject(keepCell, &kVNMediaBadgeKey);
        if (![cur isKindOfClass:[NSNumber class]] || [(NSNumber *)cur longLongValue] != expectLog) return;
        UIView *cv2 = keepCell.contentView;
        if (!cv2) return;
        UILabel *b2 = VNMediaBadgeExistingLabel(keepCell);
        if (!b2 || b2.hidden) return;
        UIView *mv2 = VNFindMediaCellView((UIView *)keepCell);
        VNMediaBadgePlace(keepCell, b2, mv2);
    });
    // (v22) Auto Layout 이 끝난 뒤 0.05초에 한 번 더 — 지연 생성 라벨/레이아웃 완료 후 최종 위치에 안착.
    //   셀 재사용으로 logID 가 바뀌었으면 무시(kVNMediaBadgeKey == expectLog 검사).
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (!keepCell) return;
        id cur = objc_getAssociatedObject(keepCell, &kVNMediaBadgeKey);
        if (![cur isKindOfClass:[NSNumber class]] || [(NSNumber *)cur longLongValue] != expectLog) return;
        UIView *cv3 = keepCell.contentView;
        if (!cv3) return;
        UILabel *b3 = VNMediaBadgeExistingLabel(keepCell);
        if (!b3 || b3.hidden) return;
        UIView *mv3 = VNFindMediaCellView((UIView *)keepCell);
        VNMediaBadgePlace(keepCell, b3, mv3);
    });
}

static void VNChatWillDisplayCell(id self, SEL _cmd, UITableView *tableView, UITableViewCell *cell,
                                  NSIndexPath *indexPath) {
    IMP orig = VNOrigFor(self, _cmd);
    if (orig) ((void (*)(id, SEL, id, id, id))orig)(self, _cmd, tableView, cell, indexPath);
    if (!vnProjectionEnabled || !vnBadgeEnabled) return;
    if (!cell || ![cell isKindOfClass:[UITableViewCell class]]) return;
    VNMediaBadgeUpdate(cell);
}

static void VNHookMediaBadge(void) {
    Class cls = NSClassFromString(@"_TtC9KakaoTalk27ChattingTableViewController");
    if (!cls) { VNLog(@"[Vanish] media badge hook — class missing"); return; }
    SEL sel = NSSelectorFromString(@"tableView:willDisplayCell:forRowAtIndexPath:");
    if (!class_getInstanceMethod(cls, sel)) { VNLog(@"[Vanish] media badge hook — selector missing"); return; }
    VNHookMethod(cls, sel, (IMP)VNChatWillDisplayCell);
    VNLog(@"[Vanish] media badge hook — ok (media view %@)",
          NSClassFromString(@"_TtC9KakaoTalk20MediaMessageCellView") ? @"ok" : @"missing");
}

#pragma mark - 2-c-2) (v17/v19/v20) 삭제 감지 훅 (NSNotificationCenter · didDeletedMessage · UIWindow sendEvent · UIAlertAction)

static int vnAlertActionLogs = 0;     // (v18) UIAlertAction handler 호출
static int vnTouchLogs = 0;           // (v19) 터치된 말풍선 셀 기록 ([Vanish][ui] touch, 최대 20회)
static int vnUiPersistLogs = 0;       // (v19) '모두에게서 삭제' 즉시 저장 ([Vanish][ui] persisted self-delete, 최대 40회)
static int vnUiPersistMissLogs = 0;   // (v19) '모두에게서 삭제' 저장 건너뜀(최근 터치 없음, 최대 10회)

// (v19) 마지막으로 터치(UITouchPhaseBegan)한 ChatBubbleCell 의 (chatId, logId, kind).
//   '모두에게서 삭제' 확인 팝업(UIAlertController)을 누를 때는 팝업 위를 터치하므로 말풍선 셀이
//   잡히지 않아 이 값이 덮어써지지 않고 그대로 유지된다.
static long long vnLastTouchedChatId = 0;
static long long vnLastTouchedLogId = 0;
static int vnLastTouchedKind = 0;
static NSTimeInterval vnLastTouchedTime = 0;   // [NSDate date].timeIntervalSince1970 (초)

// (v18) NSNotificationCenter 내부가 다른 훅 메서드를 다시 부르는 경우(예: postNotification: →
//   postNotificationName:object:userInfo:) 같은 알림을 두 번 기록/재귀하지 않도록 스레드별로
//   처리 중인 알림 이름을 기억한다.
static __thread int vnNotifDepth = 0;
static __thread char vnNotifActiveName[160];

// userInfo 에서 key 후보(대소문자 무시) 중 처음 찾은 값을 longLongValue 로 돌려준다.
static long long vn_ui_int64_ci(NSDictionary *ui, const char *wantLower) {
    if (!ui) return 0;
    for (id key in ui) {
        if (![key isKindOfClass:[NSString class]]) continue;
        const char *k = [(NSString *)key UTF8String];
        if (!k) continue;
        size_t i = 0;
        while (k[i] && wantLower[i] && vn_lc((unsigned char)k[i]) == (unsigned char)wantLower[i]) i++;
        if (k[i] == 0 && wantLower[i] == 0) {
            id v = [ui objectForKey:key];
            if ([v respondsToSelector:@selector(longLongValue)]) return [v longLongValue];
        }
    }
    return 0;
}

static long long vn_notif_log_id(NSDictionary *ui) {
    long long v = vn_ui_int64_ci(ui, "logid");
    if (v == 0) v = vn_ui_int64_ci(ui, "serverlogid");
    if (v == 0) v = vn_ui_int64_ci(ui, "log_id");
    if (v == 0) v = vn_ui_int64_ci(ui, "server_log_id");
    return v;
}

static long long vn_notif_chat_id(NSDictionary *ui) {
    long long v = vn_ui_int64_ci(ui, "chatid");
    if (v == 0) v = vn_ui_int64_ci(ui, "chat_id");
    return v;
}

// (v17/v19) 알림 하나를 공통 처리 — 이름에 delete/rewrite/blind 가 있고 logId 가 있으면 영구 저장 + 배지 갱신.
//   (v19) v18 의 [notif-logid]·[notif-chat]·[notif-loco]·[notif] 진단 로그는 노이즈라 제거했다.
//   실제 저장은 vn_persist_deleted_id 의 `[Vanish][persist]` 로그로 확인한다.
static void vn_notif_handle(NSString *nm, NSDictionary *ui) {
    if (!nm || nm.length == 0 || nm.length > 256) return;
    BOOL del = [nm rangeOfString:@"delete" options:NSCaseInsensitiveSearch].location != NSNotFound;
    BOOL rw  = [nm rangeOfString:@"rewrite" options:NSCaseInsensitiveSearch].location != NSNotFound;
    BOOL bl  = [nm rangeOfString:@"blind" options:NSCaseInsensitiveSearch].location != NSNotFound;
    if (!(del || rw || bl)) return;
    long long log = vn_notif_log_id(ui);
    if (log > 0) {
        long long chat = vn_notif_chat_id(ui);
        vn_persist_deleted_id(chat, log);
        vn_trigger_badge_refresh();
    }
}

// (v18) 같은 스레드에서 NSNotificationCenter 가 내부적으로 다른 훅 메서드를 다시 부르는
//   경우(같은 알림 이름) 중복 기록·재귀하지 않고 그대로 통과시키기 위한 진입 표시.
//   반환 YES = 중복(통과). saved 에는 이전에 처리 중이던 이름이 담긴다.
static BOOL vn_notif_enter(NSString *nm, char *saved) {
    memcpy(saved, vnNotifActiveName, sizeof(vnNotifActiveName));
    char buf[160];
    buf[0] = 0;
    if (nm) {
        const char *u = [nm UTF8String];
        if (u) {
            size_t n = strlen(u);
            if (n > sizeof(buf) - 1) n = sizeof(buf) - 1;
            memcpy(buf, u, n);
            buf[n] = 0;
        }
    }
    if (vnNotifDepth > 0 && strcmp(buf, vnNotifActiveName) == 0) return YES;
    memcpy(vnNotifActiveName, buf, sizeof(vnNotifActiveName));
    vnNotifDepth++;
    return NO;
}

static void vn_notif_leave(BOOL dup, const char *saved) {
    if (dup) return;
    memcpy(vnNotifActiveName, saved, sizeof(vnNotifActiveName));
    vnNotifDepth--;
}

// (v20) UIWindow 서브클래스 sendEvent: 훅 스캔 (정의는 아래 3) 절)
static int VNScanWindowSubclasses(void);

// (v20) 창/씬 관련 알림(UIWindowDidBecomeKey 등)이 올 때 새로 뜬 창의 실제 클래스도 훅한다.
static void vnMaybeScanWindows(NSString *nm) {
    if (nm.length == 0 || ![NSThread isMainThread]) return;
    if ([nm rangeOfString:@"Window" options:NSCaseInsensitiveSearch].location == NSNotFound &&
        [nm rangeOfString:@"Scene" options:NSCaseInsensitiveSearch].location == NSNotFound) return;
    VNScanWindowSubclasses();
}

// 1-a) -[NSNotificationCenter postNotificationName:object:userInfo:]
//    (Swift NotificationCenter.post 도 이 ObjC 메서드로 내려온다.)
static void VNPostNotificationNameUserInfo(id self, SEL _cmd, id aName, id anObject, id aUserInfo) {
    IMP orig = VNOrigFor(self, _cmd);
    NSString *nm = [aName isKindOfClass:[NSString class]] ? (NSString *)aName : nil;
    char saved[160];
    BOOL dup = vn_notif_enter(nm, saved);
    @try {
        if (orig) ((void (*)(id, SEL, id, id, id))orig)(self, _cmd, aName, anObject, aUserInfo);
        if (!dup) {
            vnMaybeScanWindows(nm);
            NSDictionary *ui = [aUserInfo isKindOfClass:[NSDictionary class]] ? (NSDictionary *)aUserInfo : nil;
            vn_notif_handle(nm, ui);
        }
    } @catch (NSException *e) { }
    vn_notif_leave(dup, saved);
}

// 1-b) -[NSNotificationCenter postNotificationName:object:] (userInfo 없음)
static void VNPostNotificationNameObject(id self, SEL _cmd, id aName, id anObject) {
    IMP orig = VNOrigFor(self, _cmd);
    NSString *nm = [aName isKindOfClass:[NSString class]] ? (NSString *)aName : nil;
    char saved[160];
    BOOL dup = vn_notif_enter(nm, saved);
    @try {
        if (orig) ((void (*)(id, SEL, id, id))orig)(self, _cmd, aName, anObject);
        if (!dup) { vnMaybeScanWindows(nm); vn_notif_handle(nm, nil); }
    } @catch (NSException *e) { }
    vn_notif_leave(dup, saved);
}

// 1-c) -[NSNotificationCenter postNotification:] (NSNotification *)
//    Swift NotificationCenter.default.post(name:object:userInfo:) 가 이 경로를 타도 잡는다.
static void VNPostNotificationObject(id self, SEL _cmd, id note) {
    IMP orig = VNOrigFor(self, _cmd);
    NSString *nm = nil;
    NSDictionary *ui = nil;
    @try {
        if ([note isKindOfClass:[NSNotification class]]) {
            NSNotification *n = (NSNotification *)note;
            id v = [n name];
            if ([v isKindOfClass:[NSString class]]) nm = (NSString *)v;
            id u = [n userInfo];
            if ([u isKindOfClass:[NSDictionary class]]) ui = (NSDictionary *)u;
        } else if (note) {
            id v = [note valueForKey:@"name"];
            if ([v isKindOfClass:[NSString class]]) nm = (NSString *)v;
            id u = [note valueForKey:@"userInfo"];
            if ([u isKindOfClass:[NSDictionary class]]) ui = (NSDictionary *)u;
        }
    } @catch (NSException *e) { nm = nil; ui = nil; }
    char saved[160];
    BOOL dup = vn_notif_enter(nm, saved);
    @try {
        if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, note);
        if (!dup) { vnMaybeScanWindows(nm); vn_notif_handle(nm, ui); }
    } @catch (NSException *e) { }
    vn_notif_leave(dup, saved);
}

// 2) -didDeletedMessage: / -onNotifyLocoSyncDelete: / -onNotifyChatMessageDeleted:
//    인자(NSNotification)의 userInfo 에서 chatId·logId 를 꺼내 영구 저장 + 배지 갱신.
static void vn_hook_notified_delete(id self, SEL _cmd, id arg, NSString *label) {
    IMP orig = VNOrigFor(self, _cmd);
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, arg);
    (void)label;
    @try {
        NSDictionary *ui = nil;
        if ([arg isKindOfClass:[NSNotification class]]) ui = [(NSNotification *)arg userInfo];
        else if ([arg isKindOfClass:[NSDictionary class]]) ui = (NSDictionary *)arg;
        else if (arg && [arg respondsToSelector:@selector(userInfo)]) {
            id u = [arg valueForKey:@"userInfo"];
            if ([u isKindOfClass:[NSDictionary class]]) ui = (NSDictionary *)u;
        }
        long long log = vn_notif_log_id(ui);
        if (log > 0) {
            long long chat = vn_notif_chat_id(ui);
            vn_persist_deleted_id(chat, log);
            vn_trigger_badge_refresh();
        }
    } @catch (NSException *e) { }
}

static void VNHookDidDeletedMessage(id self, SEL _cmd, id arg) {
    vn_hook_notified_delete(self, _cmd, arg, @"didDeletedMessage");
}
static void VNHookNotifyLocoSyncDelete(id self, SEL _cmd, id arg) {
    vn_hook_notified_delete(self, _cmd, arg, @"onNotifyLocoSyncDelete");
}
static void VNHookNotifyChatMessageDeleted(id self, SEL _cmd, id arg) {
    vn_hook_notified_delete(self, _cmd, arg, @"onNotifyChatMessageDeleted");
}

// 3) (v19/v20) UIWindow -sendEvent: — 터치 시작 지점에서 말풍선 셀을 찾아 마지막 터치 ID 로 기록.
//    (motionEnded:withEvent: 흔들기 훅과 같은 UIWindow 클래스)
//
// (v20) 말풍선 셀 판별 — 반드시 UITableViewCell/UICollectionViewCell 이면서 클래스명에 BubbleCell 또는
//   ChatBubble 이 들어간 것만 셀로 인정한다. v19 는 이름만 봐서 /ChatBubble.BubbleStatusStackView/ 같은
//   내부 UIView 에서 조기 반환 → VNCellBubbleMessage 실패(coordinator 없음) → 터치 로그가 하나도 안 찍혔다.
static BOOL VNIsBubbleCellView(UIView *v) {
    if (!v) return NO;
    if (![v isKindOfClass:[UITableViewCell class]] && ![v isKindOfClass:[UICollectionViewCell class]]) return NO;
    // (final-fast) NSStringFromClass + containsString 대신 런타임 클래스명 C 문자열 비교(할당 없음).
    //   런타임 클래스명(맹글 이름)은 NSStringFromClass 와 같은 문자열이다.
    const char *cn = class_getName(object_getClass(v));
    if (!cn) return NO;
    return (strstr(cn, "BubbleCell") != NULL || strstr(cn, "ChatBubble") != NULL);
}

static UIView *VNFindBubbleCellFromView(UIView *view) {
    UIView *v = view;
    int guard = 0;
    while (v && guard++ < 64) {
        if (VNIsBubbleCellView(v)) return v;
        v = v.superview;
    }
    return nil;
}

// (v20) CoreGraphics 심볼 없이 사각형 포함 여부(CGRectContainsPoint 와 같은 의미).
static inline BOOL VNPointInRect(CGPoint p, CGRect r) {
    if (r.size.width <= 0.0 || r.size.height <= 0.0) return NO;
    return (p.x >= r.origin.x && p.x < r.origin.x + r.size.width &&
            p.y >= r.origin.y && p.y < r.origin.y + r.size.height);
}

// (v20) 팝업(UIAlertController·메뉴)이나 버튼(UIControl) 위 터치인지 — 좌표 폴백에서 팝업 뒤에 깔린
//   말풍선을 잘못 잡아 vnLastTouched* 를 덮어쓰지 않도록 건너뛴다.
static BOOL VNTouchIsOnPopupOrControl(UIView *view) {
    UIView *v = view;
    int guard = 0;
    while (v && guard++ < 64) {
        // (final-fast) 매 터치마다 NSStringFromClass + containsString 6회 대신 C 문자열 비교(할당 없음).
        const char *cn = class_getName(object_getClass(v));
        if (cn && (strstr(cn, "Alert") || strstr(cn, "ActionSheet") || strstr(cn, "Popover") ||
                   strstr(cn, "ContextMenu") || strstr(cn, "UIMenu") || strstr(cn, "Platter"))) return YES;
        if ([v isKindOfClass:[UIControl class]]) return YES;
        v = v.superview;
    }
    return NO;
}

// (v20) v 가 root(창) 안에 보이는 상태(hidden/alpha 0 아님)인지.
static BOOL VNViewVisibleUpTo(UIView *v, UIView *root) {
    if (!v || !root) return NO;
    for (UIView *p = v; p; p = p.superview) {
        if (p.hidden || p.alpha <= 0.01) return NO;
        if (p == root) return YES;
    }
    return NO;
}

// (v20) 좌표 기반 폴백 — t.view 의 슈퍼뷰 체인에서 말풍선 셀을 못 찾았을 때(예: 투명 제스처 오버레이 위 터치),
//   self(UIWindow) 서브뷰 트리를 너비 우선으로 훑어 UITableView/UICollectionView 를 찾고,
//   pt = [t locationInView:tv] 가 tv.bounds 안이면 tv.visibleCells 중
//   CGRectContainsPoint(cell.frame, pt) 인 BubbleCell 을 돌려준다(셀 rect 는 tv 좌표로 변환해 비교).
static UIView *VNFindBubbleCellByPoint(UIWindow *win, UITouch *t) {
    if (!win || !t) return nil;
    if (VNTouchIsOnPopupOrControl(t.view)) return nil;
    UIView *queue[1024];
    int tail = 0;
    queue[tail++] = win;
    for (int head = 0; head < tail && head < 1024; head++) {
        UIView *v = queue[head];
        BOOL isTable = [v isKindOfClass:[UITableView class]];
        BOOL isColl  = !isTable && [v isKindOfClass:[UICollectionView class]];
        if (isTable || isColl) {
            if (VNViewVisibleUpTo(v, win)) {
                CGPoint pt = [t locationInView:v];
                if (VNPointInRect(pt, v.bounds)) {
                    NSArray<UIView *> *cells = isTable ? (NSArray<UIView *> *)[(UITableView *)v visibleCells]
                                                       : (NSArray<UIView *> *)[(UICollectionView *)v visibleCells];
                    for (UIView *cell in cells) {
                        if (!VNIsBubbleCellView(cell)) continue;
                        if (![cell isDescendantOfView:v]) continue;
                        CGRect r = [cell convertRect:cell.bounds toView:v];
                        if (VNPointInRect(pt, r)) return cell;
                    }
                }
            }
            continue;   // 테이블/컬렉션의 서브뷰(셀 내부)는 더 내려가지 않는다
        }
        NSArray<UIView *> *subs = v.subviews;
        NSUInteger n = subs.count;
        if (n > 32) n = 32;
        for (NSUInteger i = 0; i < n && tail < 1024; i++) queue[tail++] = subs[i];
    }
    return nil;
}

// (v20) UIWindow 서브클래스(카카오톡이 sendEvent: 를 재정의한 창)도 훅한다.
//   UIWindow 가 이미 훅된 뒤라 서브클래스가 sendEvent: 를 상속만 받으면 class_getInstanceMethod 의 IMP 가
//   이미 VNWindowSendEvent 다 → 그 IMP 를 map 에 '원본'으로 저장하면 재귀하므로, 이 경우엔 서브클래스
//   method list 에만 같은 IMP 를 얹고 map 에는 넣지 않는다(VNOrigFor 가 상위 UIWindow 항목의 진짜 원본을 찾는다).
// (final-fast) 훅한 UIWindow 서브클래스 기록 — NSString 집합 대신 Class 포인터 고정 배열(할당 없음).
#define VN_WINDOW_SEEN_MAX 16
static Class vnWindowSeenCls[VN_WINDOW_SEEN_MAX];
static int vnWindowSeenCount = 0;
static pthread_mutex_t vnWindowSeenLock = PTHREAD_MUTEX_INITIALIZER;

// 처음 보는(아직 훅하지 않은) 클래스면 기록하고 NO, 이미 본 클래스면 YES.
// 배열이 가득 차면 더 이상 기록하지 않고 YES(중복 훅 반복 방지)를 돌려준다.
static BOOL VNWindowHookSeenOnce(Class wc) {
    if (!wc) return YES;
    pthread_mutex_lock(&vnWindowSeenLock);
    BOOL seen = NO;
    for (int i = 0; i < vnWindowSeenCount; i++) {
        if (vnWindowSeenCls[i] == wc) { seen = YES; break; }
    }
    if (!seen) {
        if (vnWindowSeenCount < VN_WINDOW_SEEN_MAX) {
            vnWindowSeenCls[vnWindowSeenCount++] = wc;
        } else {
            seen = YES;
        }
    }
    pthread_mutex_unlock(&vnWindowSeenLock);
    return seen;
}

// (final-fast) UIWindow 클래스 캐시 — sendEvent 마다 NSClassFromString 하지 않는다.
static Class VNUIWindowClassCached(void) {
    static Class c;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ c = objc_getClass("UIWindow"); });
    return c;
}

static void VNWindowSendEvent(id self, SEL _cmd, UIEvent *event);   // 아래 정의

static void VNHookWindowSendEventClass(Class c) {
    if (!c) return;
    SEL sel = NSSelectorFromString(@"sendEvent:");
    if (!sel) return;
    Method m = class_getInstanceMethod(c, sel);
    if (!m) return;
    IMP cur = method_getImplementation(m);
    if (cur == (IMP)VNWindowSendEvent) {
        class_addMethod(c, sel, (IMP)VNWindowSendEvent, method_getTypeEncoding(m));
        return;
    }
    VNHookMethod(c, sel, (IMP)VNWindowSendEvent);
}

// (v20) 현재 떠 있는 모든 창(UIApplication.windows + connectedScenes 의 UIWindowScene.windows)을 훑어
//   UIWindow 가 아닌 실제 클래스의 창이 있으면 그 클래스의 sendEvent: 도 함께 스위즐한다.
static int VNScanWindowSubclasses(void) {
    int added = 0;
    @try {
        Class winCls = VNUIWindowClassCached();
        UIApplication *app = [UIApplication sharedApplication];
        if (!winCls || !app) return 0;
        NSMutableArray<UIWindow *> *wins = [NSMutableArray array];
        @try {
            NSArray *ws = app.windows;
            if ([ws isKindOfClass:[NSArray class]]) {
                for (id w in ws) {
                    if ([w isKindOfClass:[UIWindow class]] && ![wins containsObject:w]) [wins addObject:w];
                }
            }
            NSSet *scenes = app.connectedScenes;
            for (id scene in scenes) {
                if (![scene isKindOfClass:[UIWindowScene class]]) continue;
                for (id w in [(UIWindowScene *)scene windows]) {
                    if ([w isKindOfClass:[UIWindow class]] && ![wins containsObject:w]) [wins addObject:w];
                }
            }
        } @catch (NSException *e) { }
        for (UIWindow *w in wins) {
            Class wc = object_getClass(w);
            if (!wc || wc == winCls) continue;
            if (VNWindowHookSeenOnce(wc)) continue;
            VNHookWindowSendEventClass(wc);
            added++;
            VNLog(@"[Vanish][hook] installed window subclass sendEvent: %@", NSStringFromClass(wc));
        }
    } @catch (NSException *e) { }
    return added;
}

// 셀의 응답자 체인에서 UIViewController 를 찾는다(오픈채팅 판별용).
static UIViewController *VNViewControllerForResponder(UIResponder *r) {
    UIResponder *cur = r;
    int guard = 0;
    while (cur && guard++ < 64) {
        if ([cur isKindOfClass:[UIViewController class]]) return (UIViewController *)cur;
        cur = cur.nextResponder;
    }
    return nil;
}

static BOOL VNClassNameContains(id obj, NSString *needle) {
    if (!obj || needle.length == 0) return NO;
    const char *want = [needle UTF8String];
    if (!want) return NO;
    for (Class c = object_getClass(obj); c; c = class_getSuperclass(c)) {
        const char *n = class_getName(c);
        if (n && strstr(n, want) != NULL) return YES;
    }
    return NO;
}

static BOOL VNViewOrControllerIsOpenChat(UIView *cellView) {
    if (VNClassNameContains(cellView, @"OpenChat")) return YES;
    UIViewController *vc = VNViewControllerForResponder(cellView);
    if (vc && VNClassNameContains(vc, @"OpenChat")) return YES;
    return NO;
}

static void VNWindowSendEvent(id self, SEL _cmd, UIEvent *event) {
    // 터치 시작(Began)은 원본 sendEvent 로 전달하기 전에 살핀다.
    @try {
        // (v20) object_getClass(self) 가 UIWindow 가 아닌 서브클래스면(상속만 받은 창) 여기서도 그 클래스를 훅한다.
        // (final-fast) 클래스 캐시 + Class 포인터 배열 — 매 이벤트마다 NSString/집합 조회 없음.
        Class selfCls = object_getClass(self);
        Class uiWinCls = VNUIWindowClassCached();
        if (selfCls && selfCls != uiWinCls && !VNWindowHookSeenOnce(selfCls)) {
            VNHookWindowSendEventClass(selfCls);
            VNLog(@"[Vanish][hook] installed window subclass sendEvent: %@", NSStringFromClass(selfCls));
        }
        if (event && event.type == UIEventTypeTouches) {
            NSSet<UITouch *> *touches = event.allTouches;
            for (UITouch *t in touches) {
                if (t.phase != UITouchPhaseBegan) continue;
                UIView *cellView = VNFindBubbleCellFromView(t.view);
                if (!cellView && [self isKindOfClass:[UIWindow class]]) {
                    // (v20) 투명 제스처 오버레이 등 t.view 체인에서 셀을 못 찾으면 좌표 기반 폴백
                    cellView = VNFindBubbleCellByPoint((UIWindow *)self, t);
                }
                if (!cellView) continue;
                id msg = VNCellBubbleMessage((UITableViewCell *)cellView);
                if (!msg) continue;
                long long chat = 0, log = 0;
                int kind = 0;
                NSString *why = nil;
                if (!VNMediaRecordFromMessage(msg, &chat, &log, &kind, &why)) continue;
                // kind: 0=일반, 1=오픈채팅 — 셀이나 현재 뷰컨트롤러 클래스명에 OpenChat 이 있으면 1
                if (kind == 0 && VNViewOrControllerIsOpenChat(cellView)) kind = 1;
                vnLastTouchedChatId = chat;
                vnLastTouchedLogId = log;
                vnLastTouchedKind = kind;
                vnLastTouchedTime = [NSDate date].timeIntervalSince1970;
                int k = __atomic_fetch_add(&vnTouchLogs, 1, __ATOMIC_RELAXED);
                if (k < 20) VNLog(@"[Vanish][ui] touch chat=%lld log=%lld kind=%d", chat, log, kind);
            }
        }
    } @catch (NSException *e) { }
    IMP orig = VNOrigFor(self, _cmd);
    if (orig) ((void (*)(id, SEL, UIEvent *))orig)(self, _cmd, event);
}

// 4) (v18/v19) UIAlertAction +actionWithTitle:style:handler: 스위즐 —
//    title 에 "모두에게서 삭제" 가 포함되고 handler 가 실행되는 순간(사용자가 확인 버튼을 누른 순간),
//    마지막으로 터치한 말풍선(30초 이내)을 영구 저장하고 배지를 갱신한다.
typedef void (^VNAlertHandlerBlock)(UIAlertAction *action);
typedef void *(*VNAlertActionIMP)(id, SEL, NSString *, NSInteger, VNAlertHandlerBlock);

static void *VNAlertActionWithTitle(id self, SEL _cmd, NSString *title, NSInteger style, void *handlerRaw) {
    IMP orig = VNOrigFor(self, _cmd);
    VNAlertActionIMP fn = (VNAlertActionIMP)orig;
    if (!fn) return NULL;
    VNAlertHandlerBlock handler = handlerRaw ? (__bridge VNAlertHandlerBlock)handlerRaw : nil;
    VNAlertHandlerBlock wrapped = nil;
    @try {
        if (handler && [title isKindOfClass:[NSString class]] && title.length > 0 &&
            ([title rangeOfString:@"모두에게서 삭제"].location != NSNotFound ||
             [title rangeOfString:@"삭제"].location != NSNotFound)) {
            NSString *t = [title copy] ?: @"";
            BOOL selfDelete = ([t rangeOfString:@"모두에게서 삭제"].location != NSNotFound);
            wrapped = ^(UIAlertAction *action) {
                int k = __atomic_fetch_add(&vnAlertActionLogs, 1, __ATOMIC_RELAXED);
                if (k < 40) VNLog(@"[Vanish][ui] alertAction title=%@", t);
                if (selfDelete) {
                    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
                    long long chat = vnLastTouchedChatId;
                    long long log = vnLastTouchedLogId;
                    int kind = vnLastTouchedKind;
                    if (log != 0 && vnLastTouchedTime > 0 && (now - vnLastTouchedTime) < 30.0) {
                        vn_persist_deleted_id(chat, log);
                        // 메인큐 즉시 + 0.15초(persist 내부) + 0.5초 뒤 한 번 더
                        vn_trigger_badge_refresh();
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                                       dispatch_get_main_queue(), ^{
                            vn_trigger_badge_refresh();
                        });
                        int pk = __atomic_fetch_add(&vnUiPersistLogs, 1, __ATOMIC_RELAXED);
                        if (pk < 40) VNLog(@"[Vanish][ui] persisted self-delete chat=%lld log=%lld kind=%d",
                                           chat, log, kind);
                        vnLastTouchedLogId = 0;   // 한 번 저장한 터치는 재사용하지 않는다
                    } else {
                        int mk = __atomic_fetch_add(&vnUiPersistMissLogs, 1, __ATOMIC_RELAXED);
                        if (mk < 10) VNLog(@"[Vanish][ui] persisted self-delete skip — no recent touch (log=%lld age=%.1f)",
                                           log, vnLastTouchedTime > 0 ? (now - vnLastTouchedTime) : -1.0);
                    }
                }
                if (handler) handler(action);
            };
        }
    } @catch (NSException *e) { wrapped = nil; }
    if (wrapped) return fn(self, _cmd, title, style, wrapped);
    return fn(self, _cmd, title, style, handler);
}

static void vn_hook_selector_on_class(const char *clsName, const char *selName, IMP newIMP, const char *tag) {
    Class cls = NSClassFromString([NSString stringWithUTF8String:clsName]);
    SEL sel = NSSelectorFromString([NSString stringWithUTF8String:selName]);
    if (cls && sel && class_getInstanceMethod(cls, sel)) {
        VNHookMethod(cls, sel, newIMP);
        VNLog(@"[Vanish][hook] installed %s (%s)", tag, selName);
        return;
    }
    VNLog(@"[Vanish][hook] skip %s — %@", tag, cls ? @"no selector" : @"no class");
}

// (v18) NSNotificationCenter 메서드 훅 설치 — defaultCenter 의 실제 클래스가 NSNotificationCenter 와
//   다르면(서브클래스) 먼저 훅해 원본 IMP 를 정확히 보관한 뒤 슈퍼클래스를 훅한다(재귀 방지).
static void vn_hook_nc_method(Class instCls, Class nc, const char *selName, IMP newIMP, const char *tag) {
    SEL sel = NSSelectorFromString([NSString stringWithUTF8String:selName]);
    if (!sel) { VNLog(@"[Vanish][hook] skip %s", tag); return; }
    if (instCls && instCls != nc && class_getInstanceMethod(instCls, sel)) {
        VNHookMethod(instCls, sel, newIMP);
        VNLog(@"[Vanish][hook] installed %s (%@)", tag, NSStringFromClass(instCls));
    }
    if (nc && class_getInstanceMethod(nc, sel)) {
        VNHookMethod(nc, sel, newIMP);
        if (!instCls || instCls == nc) VNLog(@"[Vanish][hook] installed %s", tag);
    } else {
        VNLog(@"[Vanish][hook] skip %s", tag);
    }
}

static void VNHookDeletion(void) {
    // 0) (v19) UIWindow -sendEvent: — 터치 시작이 말풍선 셀 위이면 그 (chatId, logId, kind) 기록
    //    (motionEnded:withEvent: 흔들기 훅과 같은 UIWindow 클래스)
    Class winCls = NSClassFromString(@"UIWindow");
    SEL sendSel = NSSelectorFromString(@"sendEvent:");
    if (winCls && sendSel && class_getInstanceMethod(winCls, sendSel)) {
        VNHookMethod(winCls, sendSel, (IMP)VNWindowSendEvent);
        VNLog(@"[Vanish][hook] installed UIWindow sendEvent:");
    } else {
        VNLog(@"[Vanish][hook] skip UIWindow sendEvent:");
    }
    // 0-b) (v20) UIWindow 서브클래스가 sendEvent: 를 재정의한 경우에도 잡도록
    //    현재 떠 있는 창(UIApplication.windows + connectedScenes 의 UIWindowScene.windows)의 실제 클래스를 훅한다.
    //    앞으로 새로 뜨는 창은 창/씬 알림(vnMaybeScanWindows)과 첫 터치(VNWindowSendEvent)에서 훅한다.
    int subWinHooked = VNScanWindowSubclasses();
    VNLog(@"[Vanish][hook] UIWindow subclass sendEvent: scan — hooked %d class(es)", subWinHooked);
    // 1) (v17/v18) NSNotificationCenter 알림 훅 3종:
    //    postNotificationName:object:userInfo: + postNotificationName:object: + postNotification:
    Class nc = NSClassFromString(@"NSNotificationCenter");
    Class instCls = nc ? object_getClass([NSNotificationCenter defaultCenter]) : Nil;
    vn_hook_nc_method(instCls, nc, "postNotificationName:object:userInfo:",
                      (IMP)VNPostNotificationNameUserInfo, "postNotificationName:object:userInfo:");
    vn_hook_nc_method(instCls, nc, "postNotificationName:object:",
                      (IMP)VNPostNotificationNameObject, "postNotificationName:object:");
    vn_hook_nc_method(instCls, nc, "postNotification:",
                      (IMP)VNPostNotificationObject, "postNotification:");
    // 2) 삭제 알림 콜백 셀렉터 (없는 클래스/셀렉터는 skip — 크래시 금지)
    vn_hook_selector_on_class("_TtC9KakaoTalk27ChattingTableViewController", "didDeletedMessage:",
                              (IMP)VNHookDidDeletedMessage, "didDeletedMessage");
    vn_hook_selector_on_class("_TtC9KakaoTalk26BaseChattingViewController", "onNotifyLocoSyncDelete:",
                              (IMP)VNHookNotifyLocoSyncDelete, "onNotifyLocoSyncDelete");
    vn_hook_selector_on_class("_TtC9KakaoTalk26BaseChattingViewController", "onNotifyChatMessageDeleted:",
                              (IMP)VNHookNotifyChatMessageDeleted, "onNotifyChatMessageDeleted");
    vn_hook_selector_on_class("_TtC9KakaoTalk24BaseThreadViewController", "onNotifyLocoSyncDelete:",
                              (IMP)VNHookNotifyLocoSyncDelete, "onNotifyLocoSyncDelete(thread)");
    vn_hook_selector_on_class("_TtC9KakaoTalk24BaseThreadViewController", "onNotifyChatMessageDeleted:",
                              (IMP)VNHookNotifyChatMessageDeleted, "onNotifyChatMessageDeleted(thread)");
    // 3) (v19) v17/v18 진단 훅(ChatMessageCellViewSubmenuHandler deleteMenuAction:,
    //    MimicSubmenuHandler deleteAllActionBlock)은 제거 — '모두에게서 삭제' 는
    //    UIWindow sendEvent 터치 추적 + UIAlertAction 훅으로 처리한다.
    // 4) (v18/v19) UIAlertAction +actionWithTitle:style:handler: — 클래스 메서드(메타클래스) 스위즐
    Class uaa = NSClassFromString(@"UIAlertAction");
    SEL uaaSel = NSSelectorFromString(@"actionWithTitle:style:handler:");
    Class uaaMeta = uaa ? object_getClass(uaa) : Nil;
    if (uaaMeta && uaaSel && class_getInstanceMethod(uaaMeta, uaaSel)) {
        VNHookMethod(uaaMeta, uaaSel, (IMP)VNAlertActionWithTitle);
        VNLog(@"[Vanish][hook] installed UIAlertAction actionWithTitle:style:handler:");
    } else {
        VNLog(@"[Vanish][hook] skip UIAlertAction actionWithTitle:style:handler:");
    }
}

#pragma mark - 2-d) 오픈채팅 탭 위·아래 광고 행 공백 제거 (v7 → v8 안전 갱신 → v9 스켈레톤 행 0높이)

// 26.11.0 실측 (reports/vanish_26.11.0_v6_build.md §2-1 및 후속 추적):
//   · _TtC9KakaoTalk28OpenChatsTableViewController 의 ObjC 노출 delegate:
//       tableView:willDisplayCell:forRowAtIndexPath:  IMP 0x1013b0660
//       tableView:heightForRowAtIndexPath:            IMP 0x1013b1b64 (→ 0x1013a8e8c)
//       tableView:estimatedHeightForRowAtIndexPath:   IMP 0x1013b1b50 (→ 0x1013a8e8c)
//       tableView:heightForHeaderInSection:           IMP 0x1013b0ff0 (→ 0x1013b1028)
//   · heightForRow 공용 본문은 chat(0)·threadChat(1)·feed(4) 외에 adFitBanner(2)·feedAD(3)을
//     UITableViewAutomaticDimension 으로 반환 → delegate 가 숫자 높이를 주지 않아 셀 Auto Layout 이
//     높이를 정한다(광고 로더를 막아도 스켈레톤/빈 셀 자리가 공백으로 남는 원인).
//   · 광고 셀: _TtC8OpenLink28OpenChatsFeedADTableViewCell (feedAD),
//              _TtC8OpenLink20OpenChatBizBoardView / AdFitPM.AdFitBannerAdView / BizBoardAdView 서브뷰 (banner·bizboard)
//   → willDisplayCell 에서 광고 셀로 판별된 indexPath 만 set 에 기록하고,
//     heightForRow / estimatedHeightForRow 가 그 indexPath 에 0.0 을 반환하게 한다.
//     광고가 아닌 셀이 보이면 그 indexPath 는 set 에서 즉시 제거(일반 채팅방 행 오탐 방지).
//     set 이 바뀐 때만 dispatch_async(main) 으로 높이 재계산 1회(루프 방지: set 변화 시에만).
//   · v8: 이 테이블의 dataSource 는 UITableViewDiffableDataSource 다. v7 은 행 높이를 다시 묻기 위해
//     reloadRowsAtIndexPaths:withRowAnimation: 을 불렀는데, reloadRows 는 내부적으로 delete+insert
//     배치 갱신이고 diffable 스냅샷 적용(행 수 변경)과 겹치면
//     NSInternalInconsistencyException(Invalid update: invalid number of rows …) 을 던져 앱이 종료된다.
//     → reloadRows 를 완전히 제거하고, 행을 건드리지 않고 높이만 다시 묻는
//       beginUpdates/endUpdates 로 교체했다(동기 1회 합침 · window 에 없으면 생략 · @try/@catch 격리).
//   · 검증(26.11.0 바이너리): 네 delegate 메서드의 ObjC 타입 인코딩
//       willDisplayCell v40@0:8@16@24@32 / heightForRow·estimatedHeightForRow d32@0:8@16@24 /
//       heightForHeader d32@0:8@16q24 — 훅 함수 시그니처·CGFloat(d0) 반환과 일치.
static char kVNOpenChatAdSetKey;
static char kVNOpenChatTableKey;
static pthread_mutex_t vnOpenChatLock = PTHREAD_MUTEX_INITIALIZER;
static int vnOpenChatAdLogs = 0;
static int vnOpenChatReloadLogs = 0;
static int vnOpenChatZeroLogs = 0;
static int vnOpenChatRefreshCount = 0;
static int vnOpenChatRefreshFailLogs = 0;
static BOOL vnOpenChatRefreshPending = NO;
static BOOL vnOpenChatCollapse = YES;   // vanish.ads.hidden

static BOOL VNOCIsAdClassName(NSString *cn) {
    if (cn.length == 0) return NO;
    // (v12) 대소문자 무시(localizedCaseInsensitiveContainsString:) + ChatsListAdCell 추가.
    //   26.11.1 오픈채팅 1-2 행의 KakaoTalk.ChatsListAdCell(h=66.0) 이 광고 행이다.
    static NSArray<NSString *> *needles = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        needles = @[@"OpenChatsFeedADTableViewCell", @"OpenChatBizBoardView", @"AdFitBannerAdView",
                    @"BizBoardAdView", @"FeedAD", @"BizBoard", @"AdFit",
                    @"ChatsListAdCell", @"BizboardCollectionCell", @"ListAdCell"];
    });
    return VNClassLike(cn, needles);
}

static BOOL VNOCIsAdCell(UITableViewCell *cell) {
    if (!cell) return NO;
    if (VNOCIsAdClassName(NSStringFromClass([cell class]))) return YES;
    UIView *queue[128];
    int tail = 0;
    queue[tail++] = cell;
    for (int head = 0; head < tail && head < 128; head++) {
        UIView *v = queue[head];
        if (VNOCIsAdClassName(NSStringFromClass([v class]))) return YES;
        NSArray<UIView *> *subs = v.subviews;
        NSUInteger n = subs.count;
        if (n > 24) n = 24;
        for (NSUInteger i = 0; i < n && tail < 128; i++) queue[tail++] = subs[i];
    }
    return NO;
}

static NSMutableSet<NSIndexPath *> *VNOCAdSet(id vc) {
    NSMutableSet *s = objc_getAssociatedObject(vc, &kVNOpenChatAdSetKey);
    if (!s) {
        s = [NSMutableSet set];
        objc_setAssociatedObject(vc, &kVNOpenChatAdSetKey, s, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return s;
}

static BOOL VNOCSetContains(id vc, NSIndexPath *ip) {
    if (!vc || !ip) return NO;
    pthread_mutex_lock(&vnOpenChatLock);
    NSMutableSet *s = objc_getAssociatedObject(vc, &kVNOpenChatAdSetKey);
    BOOL has = (s && [s containsObject:ip]);
    pthread_mutex_unlock(&vnOpenChatLock);
    return has;
}

static BOOL VNOCSetSectionHasAd(id vc, NSInteger section) {
    if (!vc) return NO;
    BOOL found = NO;
    pthread_mutex_lock(&vnOpenChatLock);
    NSMutableSet *s = objc_getAssociatedObject(vc, &kVNOpenChatAdSetKey);
    if (s) {
        for (NSIndexPath *ip in s) {
            if (ip.section == section) { found = YES; break; }
        }
    }
    pthread_mutex_unlock(&vnOpenChatLock);
    return found;
}

// (v9) 테이블의 delegate(OpenChatsTableViewController) 찾기 — 셀 didMoveToWindow 에서 쓴다.
static id VNOCDelegateForTable(UITableView *tv) {
    if (!tv) return nil;
    id d = tv.delegate;
    if (d) return d;
    UIResponder *r = tv.nextResponder;
    for (int i = 0; i < 16 && r; i++, r = r.nextResponder) {
        if ([r isKindOfClass:[UIViewController class]]) return r;
    }
    return nil;
}

// set 이 바뀌었을 때 행을 넣고 빼지 않고 높이만 다시 물어보게 한다(reloadRows 금지 — diffable 충돌).
// (Undo 1.2.4) CATransaction 런타임 조회 헬퍼 — 정의는 아래(QuartzCore 섹션)에 있다.
static id VNTxn(void);

static void VNOCScheduleHeightRefresh(id vc, UITableView *tv) {
    if (!vc || !tv) return;
    // tableView 는 VC 뷰 계층이 소유하고 tv.delegate/dataSource 는 weak 라 강한 연관참조로 순환이 없다.
    objc_setAssociatedObject(vc, &kVNOpenChatTableKey, tv, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (vnOpenChatRefreshPending) return;          // 같은 런루프 턴의 여러 셀 변경은 1회 갱신으로 합친다
    vnOpenChatRefreshPending = YES;
    __weak UITableView *weakTV = tv;
    dispatch_async(dispatch_get_main_queue(), ^{
        vnOpenChatRefreshPending = NO;
        UITableView *t = weakTV;
        if (!t) return;
        if (!vnOpenChatCollapse) return;
        if (t.window == nil) return;               // 화면에 없으면 다음에 보일 때 heightForRow 가 0 을 반환
        if (vnOpenChatRefreshCount >= 256) return;  // 안전 상한 (v9: 32 → 256)
        vnOpenChatRefreshCount++;
        int k = __atomic_fetch_add(&vnOpenChatReloadLogs, 1, __ATOMIC_RELAXED);
        if (k < 8) VNLog(@"[Vanish][oc] height refresh (begin/endUpdates, no animation)");
        @try {
            // (Undo 1.2.4) 기본 beginUpdates/endUpdates 는 행 높이 변화를 UIKit 기본 애니메이션(~0.3s)으로 접어
            //   '댓글 모아보기'가 슉 올라왔다 → 애니메이션을 끈 채 즉시 접고 같은 턴에 레이아웃까지 확정한다.
            //   (reloadRowsAtIndexPaths: 금지 — diffable 스냅샷과 겹치면 NSInternalInconsistencyException)
            id caTxn = VNTxn();                        // CATransaction (QuartzCore 런타임 조회 — 링크 없음)
            BOOL caTxnOpen = NO;
            @try {
                if (caTxn) { [caTxn begin]; [caTxn setDisableActions:YES]; caTxnOpen = YES; }
                [UIView performWithoutAnimation:^{
                    [t beginUpdates];
                    [t endUpdates];
                    [t layoutIfNeeded];
                }];
            } @finally {
                if (caTxnOpen) [caTxn commit];
            }
        } @catch (NSException *e) {
            if (vnOpenChatRefreshFailLogs < 4) {
                vnOpenChatRefreshFailLogs++;
                VNLog(@"[Vanish][oc] height refresh skipped — %@: %@", e.name ?: @"?", e.reason ?: @"?");
            }
        }
    });
}

static void VNOCWillDisplayCell(id self, SEL _cmd, UITableView *tableView, UITableViewCell *cell,
                                NSIndexPath *indexPath) {
    IMP orig = VNOrigFor(self, _cmd);
    if (orig) ((void (*)(id, SEL, id, id, id))orig)(self, _cmd, tableView, cell, indexPath);
    if (!vnOpenChatCollapse || !indexPath) return;
    if (!cell || ![cell isKindOfClass:[UITableViewCell class]]) return;
    BOOL isAd = VNOCIsAdCell(cell);
    if (isAd) {
        cell.hidden = YES;
        cell.clipsToBounds = YES;
    }
    BOOL changed = NO;
    pthread_mutex_lock(&vnOpenChatLock);
    NSMutableSet *s = VNOCAdSet(self);
    if (isAd) {
        if (![s containsObject:indexPath]) { [s addObject:indexPath]; changed = YES; }
    } else {
        if ([s containsObject:indexPath]) { [s removeObject:indexPath]; changed = YES; }
    }
    pthread_mutex_unlock(&vnOpenChatLock);
    if (changed) {
        if (isAd) {
            int k = __atomic_fetch_add(&vnOpenChatAdLogs, 1, __ATOMIC_RELAXED);
            if (k < 8) VNLog(@"[Vanish][oc] ad row detected — cell %@ (%ld-%ld)",
                             NSStringFromClass([cell class]), (long)indexPath.section, (long)indexPath.row);
        }
        VNOCScheduleHeightRefresh(self, tableView);
    }
}

// 광고 행(높이 0) 판정: willDisplayCell / didMoveToWindow 가 등록한 set 만 본다.
// (v10 — v9 실행 즉시 강제종료의 원인 수정)
//   v9 는 여기서 [tableView cellForRowAtIndexPath:indexPath] 로 '보이는 셀'을 확인했는데,
//   -[UITableView cellForRowAtIndexPath:] 는 행 데이터(row data)를 만들면서
//   tableView:heightForRowAtIndexPath: / estimatedHeightForRowAtIndexPath: 를 **다시 호출**한다
//   (실측 백트레이스: cellForRowAtIndexPath: → _visibleGlobalRowsInRect: → UITableViewRowData
//    numberOfRows → _ensureSectionOffsetIsValidForSection: → UISectionRowData refreshWithSection:
//    → tableView:heightForRowAtIndexPath:). 그래서
//   heightForRow → cellForRow → heightForRow → … 무한 재귀(5만 프레임 이상) → 스택 오버플로우 SIGSEGV.
//   부팅 직후 오픈채팅 표가 첫 레이아웃에서 행 높이를 처음 물을 때 set 이 비어 있어
//   곧바로 이 줄이 실행되므로, 셀이 하나도 그려지기 전에(흰 화면) 앱이 즉시 종료된다.
//   → 높이 질의 중에는 테이블에 절대 되묻지 않는다(셀 등록은 willDisplayCell/didMoveToWindow 담당).
static _Thread_local int vnOCInsideHeightQuery = 0;   // 높이 질의 재진입 가드

static BOOL VNOCRowShouldCollapse(id self, UITableView *tableView, NSIndexPath *indexPath) {
    (void)tableView;
    if (!vnOpenChatCollapse || !indexPath) return NO;
    return VNOCSetContains(self, indexPath);
}

// 재진입 가드 래퍼 — 안쪽에서 어떤 UIKit 조회도 하지 않고 원본만 호출한다.
static CGFloat VNOCHeightForRowGuarded(id self, SEL _cmd, UITableView *tableView, NSIndexPath *indexPath);

static CGFloat VNOCHeightForRow(id self, SEL _cmd, UITableView *tableView, NSIndexPath *indexPath) {
    if (vnOCInsideHeightQuery) {
        IMP o = VNOrigFor(self, _cmd);
        return o ? ((CGFloat (*)(id, SEL, id, id))o)(self, _cmd, tableView, indexPath) : UITableViewAutomaticDimension;
    }
    vnOCInsideHeightQuery++;
    CGFloat h = VNOCHeightForRowGuarded(self, _cmd, tableView, indexPath);
    vnOCInsideHeightQuery--;
    return h;
}

static CGFloat VNOCHeightForRowGuarded(id self, SEL _cmd, UITableView *tableView, NSIndexPath *indexPath) {
    if (VNOCRowShouldCollapse(self, tableView, indexPath)) {
        int k = __atomic_fetch_add(&vnOpenChatZeroLogs, 1, __ATOMIC_RELAXED);
        if (k < 8) VNLog(@"[Vanish][oc] height 0 for ad row %ld-%ld", (long)indexPath.section, (long)indexPath.row);
        return 0.0;
    }
    IMP orig = VNOrigFor(self, _cmd);
    if (!orig) return UITableViewAutomaticDimension;
    return ((CGFloat (*)(id, SEL, id, id))orig)(self, _cmd, tableView, indexPath);
}

static CGFloat VNOCEstimatedHeightForRowGuarded(id self, SEL _cmd, UITableView *tableView, NSIndexPath *indexPath);

static CGFloat VNOCEstimatedHeightForRow(id self, SEL _cmd, UITableView *tableView, NSIndexPath *indexPath) {
    if (vnOCInsideHeightQuery) {
        IMP o = VNOrigFor(self, _cmd);
        return o ? ((CGFloat (*)(id, SEL, id, id))o)(self, _cmd, tableView, indexPath) : UITableViewAutomaticDimension;
    }
    vnOCInsideHeightQuery++;
    CGFloat h = VNOCEstimatedHeightForRowGuarded(self, _cmd, tableView, indexPath);
    vnOCInsideHeightQuery--;
    return h;
}

static CGFloat VNOCEstimatedHeightForRowGuarded(id self, SEL _cmd, UITableView *tableView, NSIndexPath *indexPath) {
    if (VNOCRowShouldCollapse(self, tableView, indexPath)) {
        int k = __atomic_fetch_add(&vnOpenChatZeroLogs, 1, __ATOMIC_RELAXED);
        if (k < 8) VNLog(@"[Vanish][oc] estimated height 0 for ad row %ld-%ld", (long)indexPath.section, (long)indexPath.row);
        return 0.0;
    }
    IMP orig = VNOrigFor(self, _cmd);
    if (!orig) return UITableViewAutomaticDimension;
    return ((CGFloat (*)(id, SEL, id, id))orig)(self, _cmd, tableView, indexPath);
}

// (v9) 오픈채팅 피드 광고 셀(OpenChatsFeedADTableViewCell)이 window 에 붙는 순간
//      indexPath 를 set 에 등록하고 hidden/clipsToBounds 처리. willDisplayCell 이
//      불리지 않거나 diffable 스냅샷 재배치로 누락되는 경우를 보완한다.
static void VNOCAdCellDidMoveToWindow(id self, SEL _cmd) {
    IMP orig = VNOrigFor(self, _cmd);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    if (!vnOpenChatCollapse) return;
    if (vnOCInsideHeightQuery) return;                  // 높이 계산 중 재진입 금지(테이블 조회 금지)
    if (![self isKindOfClass:[UITableViewCell class]]) return;
    UITableViewCell *cell = (UITableViewCell *)self;
    if (!cell.window) return;                           // window 에서 떨어질 때는 등록하지 않는다
    if (!VNOCIsAdCell(cell)) return;
    UIView *v = cell.superview;
    UITableView *tv = nil;
    for (int i = 0; i < 24 && v; i++, v = v.superview) {
        if ([v isKindOfClass:[UITableView class]]) { tv = (UITableView *)v; break; }
    }
    if (!tv) return;
    NSIndexPath *ip = [tv indexPathForCell:cell];
    if (!ip) return;
    id vc = VNOCDelegateForTable(tv);
    if (!vc) return;
    cell.hidden = YES;
    cell.clipsToBounds = YES;
    BOOL changed = NO;
    pthread_mutex_lock(&vnOpenChatLock);
    NSMutableSet *s = VNOCAdSet(vc);
    if (![s containsObject:ip]) { [s addObject:ip]; changed = YES; }
    pthread_mutex_unlock(&vnOpenChatLock);
    if (changed) {
        int k = __atomic_fetch_add(&vnOpenChatAdLogs, 1, __ATOMIC_RELAXED);
        if (k < 8) VNLog(@"[Vanish][oc] ad cell attached — %@ (%ld-%ld)",
                         NSStringFromClass([cell class]), (long)ip.section, (long)ip.row);
        VNOCScheduleHeightRefresh(vc, tv);
    }
}

// (v9) 셀이 화면에서 내려갈 때: 비광고 셀의 indexPath 만 set 에서 정리한다.
//      광고 셀의 indexPath 는 지우지 않는다(스크롤로 다시 보여질 때도 높이 0 유지).
static void VNOCDidEndDisplayingCell(id self, SEL _cmd, UITableView *tableView, UITableViewCell *cell,
                                     NSIndexPath *indexPath) {
    IMP orig = VNOrigFor(self, _cmd);
    if (orig) ((void (*)(id, SEL, id, id, id))orig)(self, _cmd, tableView, cell, indexPath);
    if (!vnOpenChatCollapse || !indexPath) return;
    if (vnOCInsideHeightQuery) return;                  // 높이 계산 중 재진입 금지
    if (!cell || ![cell isKindOfClass:[UITableViewCell class]]) return;
    if (VNOCIsAdCell(cell)) return;
    BOOL changed = NO;
    pthread_mutex_lock(&vnOpenChatLock);
    NSMutableSet *s = VNOCAdSet(self);
    if ([s containsObject:indexPath]) { [s removeObject:indexPath]; changed = YES; }
    pthread_mutex_unlock(&vnOpenChatLock);
    if (changed) VNOCScheduleHeightRefresh(self, tableView);
}

static CGFloat VNOCHeightForHeader(id self, SEL _cmd, UITableView *tableView, NSInteger section) {
    IMP orig = VNOrigFor(self, _cmd);
    CGFloat h = orig ? ((CGFloat (*)(id, SEL, id, NSInteger))orig)(self, _cmd, tableView, section) : 0.0;
    // bizboard 섹션처럼 광고 행이 들어 있는 섹션의 얇은 헤더(6.0 등)만 0 으로 줄인다
    // (일반 채팅 섹션 헤더까지 0 이 되지 않도록 광고 행이 있는 섹션으로 한정).
    if (vnOpenChatCollapse && h > 0.0 && h <= 12.0 && VNOCSetSectionHasAd(self, section)) return 0.0;
    return h;
}

static void VNHookOpenChatsTable(void) {
    Class cls = NSClassFromString(@"_TtC9KakaoTalk28OpenChatsTableViewController");
    if (!cls) { VNLog(@"[Vanish][oc] hook — class missing"); return; }
    int n = 0;
    SEL s1 = NSSelectorFromString(@"tableView:willDisplayCell:forRowAtIndexPath:");
    SEL s2 = NSSelectorFromString(@"tableView:heightForRowAtIndexPath:");
    SEL s3 = NSSelectorFromString(@"tableView:estimatedHeightForRowAtIndexPath:");
    SEL s4 = NSSelectorFromString(@"tableView:heightForHeaderInSection:");
    SEL s5 = NSSelectorFromString(@"tableView:didEndDisplayingCell:forRowAtIndexPath:");
    if (class_getInstanceMethod(cls, s1)) { VNHookMethod(cls, s1, (IMP)VNOCWillDisplayCell); n++; }
    if (class_getInstanceMethod(cls, s2)) { VNHookMethod(cls, s2, (IMP)VNOCHeightForRow); n++; }
    if (class_getInstanceMethod(cls, s3)) { VNHookMethod(cls, s3, (IMP)VNOCEstimatedHeightForRow); n++; }
    if (class_getInstanceMethod(cls, s4)) { VNHookMethod(cls, s4, (IMP)VNOCHeightForHeader); n++; }
    if (class_getInstanceMethod(cls, s5)) { VNHookMethod(cls, s5, (IMP)VNOCDidEndDisplayingCell); n++; }
    // (v9) 오픈채팅 피드 광고 스켈레톤 셀: window 부착 시점에 indexPath 등록
    Class adCellCls = NSClassFromString(@"_TtC8OpenLink28OpenChatsFeedADTableViewCell");
    SEL sMove = NSSelectorFromString(@"didMoveToWindow");
    BOOL moveHooked = NO;
    if (adCellCls && class_getInstanceMethod(adCellCls, sMove)) {
        VNHookMethod(adCellCls, sMove, (IMP)VNOCAdCellDidMoveToWindow);
        moveHooked = YES;
    }
    // (Undo 1.2.4) 오픈채팅 1-2 광고 행은 KakaoTalk.ChatsListAdCell(h=66) — 이 클래스도 window 부착 시점에 등록한다.
    //   (그동안 didMoveToSuperview 숨김 훅만 있고 didMoveToWindow 등록 훅이 빠져 있었다. 이름 기반 VNOCIsAdCell 판별,
    //    superview 체인에 UITableView 가 없으면(예: 일반채팅 목록 UICollectionView) 그대로 빠져나온다.)
    Class chatsAdCls = NSClassFromString(@"_TtC9KakaoTalk15ChatsListAdCell");
    if (chatsAdCls && class_getInstanceMethod(chatsAdCls, sMove)) {
        VNHookMethod(chatsAdCls, sMove, (IMP)VNOCAdCellDidMoveToWindow);
        moveHooked = YES;
    }
    VNLog(@"[Vanish][oc] hooks %d/5 installed, ad cell didMoveToWindow %@ (collapse %@)",
          n, moveHooked ? @"ok" : @"skip", vnOpenChatCollapse ? @"on" : @"off");
}

#pragma mark - 2-e) 일반채팅 탭 상단 광고 셀 방어

// ChatListViewController(_TtC9KakaoTalk22ChatListViewController) 의 자기 method list 에 있는
//   -collectionView:willDisplayCell:forItemAtIndexPath: (v40@0:8@16@24@32)
// 를 안전하게 스위즐한다. 원본을 먼저 호출한 뒤, section<=2 · item<5 상단 영역의 첫 20셀까지
// 남아 있는 비즈보드/광고 셀을 화면에서 숨긴다(높이·행 수는 건드리지 않는다).
// (final) 진단 로그 블록을 제거하되, 원래 로그 상한(20셀)이 함께 막던 이 방어 범위는 그대로 유지한다.
static int vnChatListTopCellsSeen = 0;

static void VNChatListWillDisplayCell(id self, SEL _cmd, UICollectionView *collectionView,
                                      UICollectionViewCell *cell, NSIndexPath *indexPath) {
    IMP orig = VNOrigFor(self, _cmd);
    if (orig) ((void (*)(id, SEL, id, id, id))orig)(self, _cmd, collectionView, cell, indexPath);
    if (!indexPath) return;
    if (indexPath.section > 2 || indexPath.item >= 5) return;
    if (vnChatListTopCellsSeen >= 20) return;
    vnChatListTopCellsSeen++;
    // (v12) 일반채팅 상단 비즈보드/광고 셀 방어: 바이너리 canDisplayBizboard 패치로 섹션 자체가
    //   안 생기도록 했고, 혹시 남아도 셀을 화면에서 숨긴다(높이는 섹션 레이아웃이 정하므로 건드리지 않음).
    if (cell) {
        NSString *cls = NSStringFromClass([cell class]) ?: @"";
        if ([cls localizedCaseInsensitiveContainsString:@"Bizboard"] ||
            [cls localizedCaseInsensitiveContainsString:@"AdCell"] ||
            [cls localizedCaseInsensitiveContainsString:@"ADCollectionCell"]) {
            cell.hidden = YES;
            cell.clipsToBounds = YES;
        }
    }
}

static void VNHookChatList(void) {
    Class cls = NSClassFromString(@"_TtC9KakaoTalk22ChatListViewController");
    if (!cls) { VNLog(@"[Vanish][chatlist] hook — class missing"); return; }
    SEL sel = NSSelectorFromString(@"collectionView:willDisplayCell:forItemAtIndexPath:");
    unsigned int n = 0;
    BOOL found = NO;
    const char *types = NULL;
    Method *list = class_copyMethodList(cls, &n);
    if (list) {
        for (unsigned int i = 0; i < n; i++) {
            if (method_getName(list[i]) == sel) {
                found = YES;
                types = method_getTypeEncoding(list[i]);
                break;
            }
        }
        free(list);
    }
    if (!found) { VNLog(@"[Vanish][chatlist] hook — own method missing"); return; }
    if (!types || strcmp(types, "v40@0:8@16@24@32") != 0) {
        VNLog(@"[Vanish][chatlist] hook skipped — type %s", types ?: "?");
        return;
    }
    VNHookMethod(cls, sel, (IMP)VNChatListWillDisplayCell);
    VNLog(@"[Vanish][chatlist] hook installed (willDisplayCell, %s)", types);
}

#pragma mark - 3) 설정 화면 (Undo 1.2.1 — 다크 글라스 팝업 · 10종 테마)

// (Undo 1.2) 흔들기 팝업(설정 카드)을 다크 글라스 UI 로 교체한다.
//   · 미니앱 시안 work/undo_popup_themes/index.html 의 10종 테마(기본: space 스페이스 워프)를
//     UIKit + CoreAnimation(QuartzCore)으로 구현 — 색·구성·전환을 시안과 같게 맞춘다.
//   · 테마는 팝업 안 두 스위처(헤더 '테마' 5열×2행 스와치 서랍 · 푸터 ‹ 테마명 › 순환)로 바꾸고
//     NSUserDefaults 키 vanish.popup.theme.v1 에 클론 번들별로 저장한다.
//   · 기존 Undo 1.1 기능·토글 5개(광고 숨김 · 삭제된 메시지 보기 · [삭제됨] 표시 ·
//     흔들어서 메뉴 열기 · 진동 피드백)와 안내 3행(상단 길게 누르기 · 버전 · 적용 중인 패치),
//     동작·내부 키는 그대로 유지한다.
//   · 타이머 없음 — 반복 연출은 CoreAnimation 반복 애니메이션에만 맡기고, 파티클은 순간 버스트 후
//     CATransaction 완료 블록에서 레이어를 일괄 제거한다(메모리/CPU 가볍게, 메인스레드 블로킹 없음).

#define VN_POPUP_THEME_DEFAULT_INDEX 8   // space (스페이스 워프)

typedef NS_ENUM(NSInteger, VNFxMode) {
    VNFxNone = 0,
    VNFxStars,      // space: 별빛 트윙클
    VNFxScan,       // matrix: CRT 스캔라인 + 스캔 바
    VNFxOcean,      // ocean: 아쿠아 물결 블롭 드리프트
    VNFxChrome,     // chrome: 실버 그라데이션 슬라이드
    VNFxSunset      // sunset: 노을 네뷸라 블롭 드리프트
};

typedef NS_ENUM(NSInteger, VNBurstMode) {
    VNBurstNone = 0,
    VNBurstSpark,   // 별가루/스파크 방사
    VNBurstWarp,    // 스페이스 워프 스트릭
    VNBurstBubble,  // 물방울 상승
    VNBurstMatrix,  // 01UNDO$# 글리프 낙하
    VNBurstDust     // 금빛 먼지
};

static UIColor *VNHexColor(uint32_t rgb, CGFloat alpha) {
    return [UIColor colorWithRed:((CGFloat)((rgb >> 16) & 0xFFU)) / 255.0
                           green:((CGFloat)((rgb >> 8) & 0xFFU)) / 255.0
                            blue:((CGFloat)(rgb & 0xFFU)) / 255.0
                           alpha:alpha];
}

static NSArray *VNCGColors(NSArray *colors) {
    NSMutableArray *a = [NSMutableArray arrayWithCapacity:colors.count];
    for (UIColor *c in colors) {
        [a addObject:(__bridge id)c.CGColor];
    }
    return a;
}

static inline CGFloat VNRand01(void) {
    return (CGFloat)arc4random_uniform(10000U) / 10000.0;
}

static void VNLightHaptic(void) {
    if (![NSThread isMainThread]) return;
    if (!VNBool(kKeyHaptics, YES)) return;
    UIImpactFeedbackGenerator *g = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [g prepare];
    [g impactOccurred];
}

#pragma mark - 3-a) 무링크 CoreAnimation 헬퍼 (QuartzCore 프레임워크 링크 심볼 미참조)

// 빌드 워크플로(vanish.yml)는 -framework Foundation -framework UIKit 만 링크한다(워크플로 파일은 수정 불가).
// CoreAnimation(QuartzCore) 클래스는 objc_getClass 로, 상수는 dlsym 으로 런타임 조회하고,
// 3D 행렬 연산(CATransform3D*)은 자체 구현한다. 메시지 전송은 모두 objc_msgSend 경유라 링크 심볼이 없다.

static Class VNCAClassNamed(const char *name) {
    return (Class)objc_getClass(name);
}

static id VNCAClassObject(const char *name) {
    Class c = (Class)objc_getClass(name);
    if (!c) return nil;
    id obj = [(id)c alloc];
    return [obj init];
}

static NSString *VNCAConstString(const char *sym) {
    static void *lib = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lib = dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore", RTLD_LAZY | RTLD_LOCAL);
    });
    if (!lib) return nil;
    void *addr = dlsym(lib, sym);
    if (!addr) return nil;
    const void *cf = *(const void * const *)addr;
    if (!cf) return nil;
    return (__bridge NSString *)cf;
}

static CALayer *VNNewLayer(void) { return (CALayer *)VNCAClassObject("CALayer"); }
static CAGradientLayer *VNNewGradientLayer(void) { return (CAGradientLayer *)VNCAClassObject("CAGradientLayer"); }
static CAReplicatorLayer *VNNewReplicatorLayer(void) { return (CAReplicatorLayer *)VNCAClassObject("CAReplicatorLayer"); }
static CATextLayer *VNNewTextLayer(void) { return (CATextLayer *)VNCAClassObject("CATextLayer"); }

static id VNNewBasicAnimation(NSString *keyPath) {
    Class c = VNCAClassNamed("CABasicAnimation");
    return c ? [(id)c animationWithKeyPath:keyPath] : nil;
}
static id VNNewKeyframeAnimation(NSString *keyPath) {
    Class c = VNCAClassNamed("CAKeyframeAnimation");
    return c ? [(id)c animationWithKeyPath:keyPath] : nil;
}
static id VNNewAnimationGroup(void) {
    Class c = VNCAClassNamed("CAAnimationGroup");
    return c ? [(id)c animation] : nil;
}
static id VNNewTimingCurve(float c1x, float c1y, float c2x, float c2y) {
    Class c = VNCAClassNamed("CAMediaTimingFunction");
    return c ? [(id)c functionWithControlPoints:c1x :c1y :c2x :c2y] : nil;
}
static id VNCurveLinear(void) { return VNNewTimingCurve(0.0f, 0.0f, 1.0f, 1.0f); }
static id VNCurveEaseIn(void) { return VNNewTimingCurve(0.42f, 0.0f, 1.0f, 1.0f); }
static id VNCurveEaseOut(void) { return VNNewTimingCurve(0.0f, 0.0f, 0.58f, 1.0f); }
static id VNCurveEaseInOut(void) { return VNNewTimingCurve(0.42f, 0.0f, 0.58f, 1.0f); }

static id VNTxn(void) { return (id)VNCAClassNamed("CATransaction"); }

static NSString *VNGradConic(void) { return VNCAConstString("kCAGradientLayerConic") ?: @"conic"; }
static NSString *VNGradAxial(void) { return VNCAConstString("kCAGradientLayerAxial") ?: @"axial"; }
static NSString *VNGradRadial(void) { return VNCAConstString("kCAGradientLayerRadial") ?: @"radial"; }
static NSString *VNTextAlignCenter(void) { return VNCAConstString("kCAAlignmentCenter") ?: @"center"; }

// CATransform3D — 4x4 행렬(행 벡터 규약) 자체 연산 (QuartzCore 함수 미참조)
static CATransform3D VN3DFromArray(const CGFloat m[16]) {
    CATransform3D t;
    t.m11 = m[0];  t.m12 = m[1];  t.m13 = m[2];  t.m14 = m[3];
    t.m21 = m[4];  t.m22 = m[5];  t.m23 = m[6];  t.m24 = m[7];
    t.m31 = m[8];  t.m32 = m[9];  t.m33 = m[10]; t.m34 = m[11];
    t.m41 = m[12]; t.m42 = m[13]; t.m43 = m[14]; t.m44 = m[15];
    return t;
}
static void VN3DToArray(CATransform3D t, CGFloat m[16]) {
    m[0] = t.m11;  m[1] = t.m12;  m[2] = t.m13;  m[3] = t.m14;
    m[4] = t.m21;  m[5] = t.m22;  m[6] = t.m23;  m[7] = t.m24;
    m[8] = t.m31;  m[9] = t.m32;  m[10] = t.m33; m[11] = t.m34;
    m[12] = t.m41; m[13] = t.m42; m[14] = t.m43; m[15] = t.m44;
}
static CATransform3D VN3DIdentity(void) {
    const CGFloat m[16] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
    return VN3DFromArray(m);
}
static CATransform3D VN3DMul(CATransform3D a, CATransform3D b) {
    CGFloat A[16], B[16], R[16];
    VN3DToArray(a, A);
    VN3DToArray(b, B);
    for (int r = 0; r < 4; r++) {
        for (int c = 0; c < 4; c++) {
            R[r * 4 + c] = A[r * 4 + 0] * B[0 * 4 + c] + A[r * 4 + 1] * B[1 * 4 + c] +
                           A[r * 4 + 2] * B[2 * 4 + c] + A[r * 4 + 3] * B[3 * 4 + c];
        }
    }
    return VN3DFromArray(R);
}
static CATransform3D VN3DTranslate(CATransform3D t, CGFloat tx, CGFloat ty, CGFloat tz) {
    CATransform3D tr = VN3DIdentity();
    tr.m41 = tx; tr.m42 = ty; tr.m43 = tz;
    return VN3DMul(t, tr);
}
static CATransform3D VN3DScale(CATransform3D t, CGFloat sx, CGFloat sy, CGFloat sz) {
    CATransform3D sc = VN3DIdentity();
    sc.m11 = sx; sc.m22 = sy; sc.m33 = sz;
    return VN3DMul(t, sc);
}
static CATransform3D VN3DRotate(CATransform3D t, CGFloat angle, CGFloat x, CGFloat y, CGFloat z) {
    CGFloat len = sqrt(x * x + y * y + z * z);
    if (len < 1e-9) return t;
    x /= len; y /= len; z /= len;
    CGFloat c = cos(angle), s = sin(angle), cc = 1.0 - c;
    CATransform3D r = VN3DIdentity();
    r.m11 = c + x * x * cc;     r.m12 = x * y * cc + z * s;  r.m13 = x * z * cc - y * s;
    r.m21 = y * x * cc - z * s; r.m22 = c + y * y * cc;      r.m23 = y * z * cc + x * s;
    r.m31 = z * x * cc + y * s; r.m32 = z * y * cc - x * s;  r.m33 = c + z * z * cc;
    return VN3DMul(t, r);
}
static CATransform3D VN3DTranslation(CGFloat tx, CGFloat ty, CGFloat tz) {
    CATransform3D t = VN3DIdentity();
    t.m41 = tx; t.m42 = ty; t.m43 = tz;
    return t;
}

#pragma mark - 3-a) 테마 정의 (10종)

@interface VNTheme : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, copy) NSString *shortName;
@property (nonatomic, copy) NSString *fullName;
@property (nonatomic, copy) NSString *sub;
@property (nonatomic, strong) NSArray *borderColors;     // UIColor[]
@property (nonatomic, assign) BOOL borderConic;
@property (nonatomic, assign) CGFloat spin;              // 회전 주기(초), 0 = 없음
@property (nonatomic, assign) BOOL borderPulse;          // neon
@property (nonatomic, assign) CGPoint borderStart, borderEnd;
@property (nonatomic, strong) NSArray *innerColors;
@property (nonatomic, strong) NSArray *innerLocs;
@property (nonatomic, assign) BOOL innerRadial;
@property (nonatomic, assign) CGPoint innerStart, innerEnd;
@property (nonatomic, strong) UIColor *accent;
@property (nonatomic, strong) UIColor *switchA, *switchB, *glow;
@property (nonatomic, strong) UIColor *rowBg, *rowBorder;
@property (nonatomic, strong) NSArray *swatch;
@property (nonatomic, assign) BOOL swatchConic;
@property (nonatomic, assign) VNFxMode fx;
@property (nonatomic, assign) VNBurstMode burst;
@property (nonatomic, strong) NSArray *burstColors;
@property (nonatomic, assign) BOOL flipIn;
@end

@implementation VNTheme
- (instancetype)init {
    self = [super init];
    if (self) {
        _borderStart = CGPointMake(0.0, 0.0);
        _borderEnd = CGPointMake(1.0, 1.0);
        _innerStart = CGPointMake(0.05, 0.0);
        _innerEnd = CGPointMake(0.95, 1.0);
        _rowBg = [UIColor colorWithWhite:1.0 alpha:0.07];
        _rowBorder = [UIColor colorWithWhite:1.0 alpha:0.10];
    }
    return self;
}
@end

static NSArray *VNThemes(void) {
    static NSArray *themes = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray *a = [NSMutableArray arrayWithCapacity:10];

        // 1. 오로라 프리즘
        {
            VNTheme *t = [[VNTheme alloc] init];
            t.key = @"aurora"; t.shortName = @"오로라"; t.fullName = @"오로라 프리즘";
            t.sub = @"프리즘 테두리 회전 · 광택 스윕";
            t.borderColors = @[VNHexColor(0x4ef2ff, 1.0), VNHexColor(0x7c5cff, 1.0), VNHexColor(0xff58c4, 1.0),
                               VNHexColor(0xffd86f, 1.0), VNHexColor(0x4ef2ff, 1.0)];
            t.borderConic = YES; t.spin = 5.5;
            t.innerColors = @[VNHexColor(0x161a2e, 0.88), VNHexColor(0x0c0f1c, 0.92)];
            t.accent = VNHexColor(0x9fe8ff, 1.0);
            t.switchA = VNHexColor(0x43e5ff, 1.0); t.switchB = VNHexColor(0x8b5cf6, 1.0);
            t.glow = VNHexColor(0x7296ff, 0.65);
            t.swatch = @[VNHexColor(0x4ef2ff, 1.0), VNHexColor(0x7c5cff, 1.0), VNHexColor(0xff58c4, 1.0), VNHexColor(0xffd86f, 1.0)];
            t.swatchConic = YES;
            t.fx = VNFxNone; t.burst = VNBurstSpark;
            t.burstColors = @[VNHexColor(0x4ef2ff, 1.0), VNHexColor(0xa78bfa, 1.0), VNHexColor(0xff58c4, 1.0), VNHexColor(0xfde68a, 1.0)];
            t.flipIn = NO;
            [a addObject:t];
        }
        // 2. 옵시디언 골드 (GV90)
        {
            VNTheme *t = [[VNTheme alloc] init];
            t.key = @"gold"; t.shortName = @"골드"; t.fullName = @"옵시디언 골드";
            t.sub = @"GV90 매트 블랙 · 샴페인 골드";
            t.borderColors = @[VNHexColor(0x8c6d46, 1.0), VNHexColor(0xe6cfa9, 1.0), VNHexColor(0x6b5335, 1.0),
                               VNHexColor(0xc9a97e, 1.0), VNHexColor(0x8c6d46, 1.0)];
            t.borderConic = YES; t.spin = 8.0;
            t.innerColors = @[VNHexColor(0x141311, 0.94), VNHexColor(0x0b0b0d, 0.96)];
            t.accent = VNHexColor(0xe2c598, 1.0);
            t.switchA = VNHexColor(0xd8ba8d, 1.0); t.switchB = VNHexColor(0x9d7a4f, 1.0);
            t.glow = VNHexColor(0xc9a97e, 0.52);
            t.rowBg = VNHexColor(0xc9a97e, 0.06); t.rowBorder = VNHexColor(0xc9a97e, 0.16);
            t.swatch = @[VNHexColor(0xf5deb3, 1.0), VNHexColor(0xc9a97e, 1.0), VNHexColor(0x8c6d46, 1.0)];
            t.fx = VNFxNone; t.burst = VNBurstNone;
            t.flipIn = NO;
            [a addObject:t];
        }
        // 3. 네온 펄스
        {
            VNTheme *t = [[VNTheme alloc] init];
            t.key = @"neon"; t.shortName = @"네온"; t.fullName = @"네온 펄스";
            t.sub = @"시안·마젠타 글로우 · 펄스 링";
            t.borderColors = @[VNHexColor(0x00f0ff, 1.0), VNHexColor(0xff2a85, 1.0), VNHexColor(0x00f0ff, 1.0)];
            t.borderConic = NO; t.borderPulse = YES;
            t.innerColors = @[VNHexColor(0x070c18, 0.93), VNHexColor(0x0e0716, 0.95)];
            t.accent = VNHexColor(0x5ceeff, 1.0);
            t.switchA = VNHexColor(0x00e5ff, 1.0); t.switchB = VNHexColor(0xff2a85, 1.0);
            t.glow = VNHexColor(0x00f0ff, 0.60);
            t.rowBg = VNHexColor(0x00f0ff, 0.05); t.rowBorder = VNHexColor(0x00f0ff, 0.18);
            t.swatch = @[VNHexColor(0x00f0ff, 1.0), VNHexColor(0xff2a85, 1.0), VNHexColor(0xffffff, 1.0)];
            t.fx = VNFxNone; t.burst = VNBurstSpark;
            t.burstColors = @[VNHexColor(0x00f0ff, 1.0), VNHexColor(0xff2a85, 1.0), VNHexColor(0xffffff, 1.0)];
            t.flipIn = YES;
            [a addObject:t];
        }
        // 4. 홀로그램 3D
        {
            VNTheme *t = [[VNTheme alloc] init];
            t.key = @"holo"; t.shortName = @"홀로"; t.fullName = @"홀로그램 3D";
            t.sub = @"카드를 손가락으로 기울여 보세요";
            t.borderColors = @[VNHexColor(0xffffff, 0.85), VNHexColor(0x7ddcff, 0.90),
                               VNHexColor(0xff96eb, 0.90), VNHexColor(0xfff4b4, 0.85)];
            t.borderConic = NO;
            t.innerColors = @[VNHexColor(0x1e2434, 0.84), VNHexColor(0x111622, 0.92)];
            t.accent = VNHexColor(0xe6f6ff, 1.0);
            t.switchA = VNHexColor(0x8ee5ff, 1.0); t.switchB = VNHexColor(0xff99df, 1.0);
            t.glow = VNHexColor(0xaadcff, 0.55);
            t.rowBorder = [UIColor colorWithWhite:1.0 alpha:0.14];
            t.swatch = @[VNHexColor(0xffffff, 1.0), VNHexColor(0x8ee5ff, 1.0), VNHexColor(0xff99df, 1.0)];
            t.fx = VNFxNone; t.burst = VNBurstNone;
            t.flipIn = YES;
            [a addObject:t];
        }
        // 5. 젤리 파티클
        {
            VNTheme *t = [[VNTheme alloc] init];
            t.key = @"jelly"; t.shortName = @"젤리"; t.fullName = @"젤리 파티클";
            t.sub = @"리퀴드 젤리 팝 + 별가루 버스트";
            t.borderColors = @[VNHexColor(0x7c3aed, 1.0), VNHexColor(0x3b82f6, 1.0), VNHexColor(0xec4899, 1.0),
                               VNHexColor(0xf59e0b, 1.0), VNHexColor(0x7c3aed, 1.0)];
            t.borderConic = YES; t.spin = 4.2;
            t.innerColors = @[VNHexColor(0x20103a, 0.89), VNHexColor(0x0f122e, 0.94)];
            t.accent = VNHexColor(0xf9a8d4, 1.0);
            t.switchA = VNHexColor(0xec4899, 1.0); t.switchB = VNHexColor(0xf59e0b, 1.0);
            t.glow = VNHexColor(0xec4899, 0.58);
            t.swatch = @[VNHexColor(0x7c3aed, 1.0), VNHexColor(0xec4899, 1.0), VNHexColor(0xf59e0b, 1.0)];
            t.fx = VNFxNone; t.burst = VNBurstSpark;
            t.burstColors = @[VNHexColor(0xfde047, 1.0), VNHexColor(0xf472b6, 1.0), VNHexColor(0x60a5fa, 1.0), VNHexColor(0xa78bfa, 1.0)];
            t.flipIn = NO;
            [a addObject:t];
        }
        // 6. 리퀴드 크롬
        {
            VNTheme *t = [[VNTheme alloc] init];
            t.key = @"chrome"; t.shortName = @"크롬"; t.fullName = @"리퀴드 크롬";
            t.sub = @"녹은 실버 메탈 광택 · 플래티넘";
            t.borderColors = @[VNHexColor(0xffffff, 1.0), VNHexColor(0x7e8794, 1.0), VNHexColor(0xe9edf2, 1.0),
                               VNHexColor(0x383f4a, 1.0), VNHexColor(0xf5f7fa, 1.0), VNHexColor(0x6d7684, 1.0),
                               VNHexColor(0xffffff, 1.0)];
            t.borderConic = YES; t.spin = 5.8;
            t.innerColors = @[VNHexColor(0x2c313a, 0.92), VNHexColor(0x101318, 0.97), VNHexColor(0x383e48, 0.88)];
            t.innerLocs = @[@0.0, @0.58, @1.0];
            t.accent = VNHexColor(0xeef2f7, 1.0);
            t.switchA = VNHexColor(0xf8fafc, 1.0); t.switchB = VNHexColor(0x94a3b8, 1.0);
            t.glow = VNHexColor(0xe2e8f0, 0.50);
            t.rowBg = [UIColor colorWithWhite:1.0 alpha:0.07]; t.rowBorder = VNHexColor(0xe2e8f0, 0.20);
            t.swatch = @[VNHexColor(0xffffff, 1.0), VNHexColor(0xcbd5e1, 1.0), VNHexColor(0x94a3b8, 1.0)];
            t.fx = VNFxChrome; t.burst = VNBurstNone;
            t.flipIn = YES;
            [a addObject:t];
        }
        // 7. 딥 오션
        {
            VNTheme *t = [[VNTheme alloc] init];
            t.key = @"ocean"; t.shortName = @"오션"; t.fullName = @"딥 오션";
            t.sub = @"일렁이는 물결 윤슬 · 아쿠아 글래스";
            t.borderColors = @[VNHexColor(0x06b6d4, 1.0), VNHexColor(0x0ea5e9, 1.0), VNHexColor(0x2dd4bf, 1.0),
                               VNHexColor(0x1d4ed8, 1.0), VNHexColor(0x06b6d4, 1.0)];
            t.borderConic = YES; t.spin = 7.2;
            t.innerColors = @[VNHexColor(0x06263a, 0.88), VNHexColor(0x041426, 0.95)];
            t.accent = VNHexColor(0x86e9f5, 1.0);
            t.switchA = VNHexColor(0x2dd4bf, 1.0); t.switchB = VNHexColor(0x0284c7, 1.0);
            t.glow = VNHexColor(0x2dd4bf, 0.62);
            t.rowBg = VNHexColor(0x0e7490, 0.16); t.rowBorder = VNHexColor(0x5eead4, 0.20);
            t.swatch = @[VNHexColor(0x99f6e4, 1.0), VNHexColor(0x38bdf8, 1.0), VNHexColor(0x2dd4bf, 1.0)];
            t.fx = VNFxOcean; t.burst = VNBurstBubble;
            t.burstColors = @[VNHexColor(0x99f6e4, 1.0), VNHexColor(0x38bdf8, 1.0), VNHexColor(0x2dd4bf, 1.0), VNHexColor(0xe0f2fe, 1.0)];
            t.flipIn = NO;
            [a addObject:t];
        }
        // 8. 사이버 매트릭스
        {
            VNTheme *t = [[VNTheme alloc] init];
            t.key = @"matrix"; t.shortName = @"매트릭스"; t.fullName = @"사이버 매트릭스";
            t.sub = @"CRT SCANLINE // PHOSPHOR GREEN";
            t.borderColors = @[VNHexColor(0x22c55e, 1.0), VNHexColor(0x059669, 1.0), VNHexColor(0x4ade80, 1.0), VNHexColor(0x065f46, 1.0)];
            t.borderConic = NO;
            t.borderStart = CGPointMake(0.15, 0.0); t.borderEnd = CGPointMake(0.85, 1.0);
            t.innerColors = @[VNHexColor(0x030e09, 0.95), VNHexColor(0x020906, 0.97)];
            t.accent = VNHexColor(0x4ade80, 1.0);
            t.switchA = VNHexColor(0x22c55e, 1.0); t.switchB = VNHexColor(0x15803d, 1.0);
            t.glow = VNHexColor(0x4ade80, 0.68);
            t.rowBg = VNHexColor(0x14532d, 0.18); t.rowBorder = VNHexColor(0x4ade80, 0.22);
            t.swatch = @[VNHexColor(0x4ade80, 1.0), VNHexColor(0x22c55e, 1.0), VNHexColor(0x065f46, 1.0)];
            t.fx = VNFxScan; t.burst = VNBurstMatrix;
            t.burstColors = @[VNHexColor(0x4ade80, 1.0), VNHexColor(0x22c55e, 1.0), VNHexColor(0xbbf7d0, 1.0)];
            t.flipIn = YES;
            [a addObject:t];
        }
        // 9. 스페이스 워프 (기본)
        {
            VNTheme *t = [[VNTheme alloc] init];
            t.key = @"space"; t.shortName = @"스페이스"; t.fullName = @"스페이스 워프";
            t.sub = @"밤하늘 별빛 · 워프 스트릭 연출";
            t.borderColors = @[VNHexColor(0x6366f1, 1.0), VNHexColor(0x1e1b4b, 1.0), VNHexColor(0x38bdf8, 1.0),
                               VNHexColor(0xa855f7, 1.0), VNHexColor(0x6366f1, 1.0)];
            t.borderConic = YES; t.spin = 9.0;
            t.innerColors = @[VNHexColor(0x28225c, 0.92), VNHexColor(0x070918, 0.97)];
            t.innerLocs = @[@0.0, @0.68];
            t.innerRadial = YES;
            t.innerStart = CGPointMake(0.5, 0.0); t.innerEnd = CGPointMake(1.0, 0.70);
            t.accent = VNHexColor(0xbcc8ff, 1.0);
            t.switchA = VNHexColor(0x6366f1, 1.0); t.switchB = VNHexColor(0x38bdf8, 1.0);
            t.glow = VNHexColor(0x6366f1, 0.56);
            t.rowBg = VNHexColor(0x4338ca, 0.14); t.rowBorder = VNHexColor(0xa5b4fc, 0.18);
            t.swatch = @[VNHexColor(0x6366f1, 1.0), VNHexColor(0x38bdf8, 1.0), VNHexColor(0xa855f7, 1.0)];
            t.fx = VNFxStars; t.burst = VNBurstWarp;
            t.burstColors = @[VNHexColor(0xffffff, 1.0), VNHexColor(0xbae6fd, 1.0), VNHexColor(0xc4b5fd, 1.0), VNHexColor(0x818cf8, 1.0)];
            t.flipIn = YES;
            [a addObject:t];
        }
        // 10. 선셋 네뷸라
        {
            VNTheme *t = [[VNTheme alloc] init];
            t.key = @"sunset"; t.shortName = @"선셋"; t.fullName = @"선셋 네뷸라";
            t.sub = @"노을빛 코랄·바이올렛 · 금빛 먼지";
            t.borderColors = @[VNHexColor(0xfb7185, 1.0), VNHexColor(0xf97316, 1.0), VNHexColor(0xfbbf24, 1.0),
                               VNHexColor(0xa855f7, 1.0), VNHexColor(0xfb7185, 1.0)];
            t.borderConic = YES; t.spin = 6.4;
            t.innerColors = @[VNHexColor(0x36122e, 0.90), VNHexColor(0x140b22, 0.95), VNHexColor(0x301418, 0.92)];
            t.innerLocs = @[@0.0, @0.62, @1.0];
            t.accent = VNHexColor(0xffb49a, 1.0);
            t.switchA = VNHexColor(0xfb7185, 1.0); t.switchB = VNHexColor(0xf59e0b, 1.0);
            t.glow = VNHexColor(0xfb923c, 0.60);
            t.rowBg = VNHexColor(0xfb7185, 0.10); t.rowBorder = VNHexColor(0xfdba74, 0.20);
            t.swatch = @[VNHexColor(0xfbbf24, 1.0), VNHexColor(0xfb7185, 1.0), VNHexColor(0xa855f7, 1.0)];
            t.fx = VNFxSunset; t.burst = VNBurstDust;
            t.burstColors = @[VNHexColor(0xfde68a, 1.0), VNHexColor(0xfb923c, 1.0), VNHexColor(0xfb7185, 1.0), VNHexColor(0xc084fc, 1.0)];
            t.flipIn = NO;
            [a addObject:t];
        }

        themes = [a copy];
    });
    return themes;
}

static NSInteger VNThemeIndexOfKey(NSString *key) {
    NSArray *ts = VNThemes();
    for (NSInteger i = 0; i < (NSInteger)ts.count; i++) {
        if ([((VNTheme *)ts[i]).key isEqualToString:key]) return i;
    }
    return VN_POPUP_THEME_DEFAULT_INDEX;
}

#pragma mark - 3-b) 다크 글라스 부품 (스와치 점 · 글로우 스위치 · 테마 칸 · 알약 버튼 · 설정 행)

@interface VNSwatchDotView : UIView
- (void)setColors:(NSArray *)colors conic:(BOOL)conic;
@end

@implementation VNSwatchDotView {
    CAGradientLayer *_grad;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.backgroundColor = [UIColor clearColor];
        _grad = VNNewGradientLayer();
        _grad.masksToBounds = YES;
        [self.layer addSublayer:_grad];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    _grad.frame = self.bounds;
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    _grad.cornerRadius = (w < h ? w : h) / 2.0;
}
- (void)setColors:(NSArray *)colors conic:(BOOL)conic {
    if (!colors.count) return;
    NSMutableArray *cg = [NSMutableArray arrayWithCapacity:colors.count + 1];
    for (UIColor *c in colors) {
        [cg addObject:(__bridge id)c.CGColor];
    }
    if (conic) {
        [cg addObject:(__bridge id)((UIColor *)colors.firstObject).CGColor];
    }
    _grad.type = conic ? VNGradConic() : VNGradAxial();
    _grad.colors = cg;
    _grad.locations = nil;
    if (conic) {
        _grad.startPoint = CGPointMake(0.5, 0.5);
        _grad.endPoint = CGPointMake(1.0, 0.5);
    } else {
        _grad.startPoint = CGPointMake(0.0, 0.0);
        _grad.endPoint = CGPointMake(1.0, 1.0);
    }
}
@end

@interface VNGlassSwitch : UIControl
@property (nonatomic, assign, getter=isOn) BOOL on;
- (void)setOn:(BOOL)on animated:(BOOL)animated;
- (void)setOnColorA:(UIColor *)a colorB:(UIColor *)b glow:(UIColor *)glow;
@end

@implementation VNGlassSwitch {
    CAGradientLayer *_track;
    UIView *_knob;
    UIColor *_colA, *_colB, *_glowCol;
    BOOL _on;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:CGRectMake(0.0, 0.0, 48.0, 28.0)];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        _colA = VNHexColor(0x6366f1, 1.0);
        _colB = VNHexColor(0x38bdf8, 1.0);
        _glowCol = VNHexColor(0x6366f1, 1.0);
        _track = VNNewGradientLayer();
        _track.cornerRadius = 14.0;
        _track.masksToBounds = YES;
        _track.startPoint = CGPointMake(0.0, 0.0);
        _track.endPoint = CGPointMake(1.0, 1.0);
        [self.layer addSublayer:_track];
        _knob = [[UIView alloc] initWithFrame:CGRectMake(3.0, 3.0, 22.0, 22.0)];
        _knob.backgroundColor = [UIColor whiteColor];
        _knob.layer.cornerRadius = 11.0;
        _knob.layer.shadowColor = [UIColor blackColor].CGColor;
        _knob.layer.shadowOpacity = 0.35;
        _knob.layer.shadowRadius = 3.0;
        _knob.layer.shadowOffset = CGSizeMake(0.0, 2.0);
        _knob.userInteractionEnabled = NO;
        [self addSubview:_knob];
        self.layer.shadowOffset = CGSizeMake(0.0, 0.0);
        self.layer.shadowRadius = 7.0;
        self.layer.shadowOpacity = 0.0;
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        [self addTarget:self action:@selector(vnSwitchTapped) forControlEvents:UIControlEventTouchUpInside];
        _on = YES;
        [self refreshTrack];
    }
    return self;
}
- (CGSize)intrinsicContentSize { return CGSizeMake(48.0, 28.0); }
- (CGRect)knobFrame {
    // (Undo 1.2.1) 고정 23.0 이 아니라 실제 bounds 폭에서 계산 — 어떤 레이아웃 패스에서도 노브가 오른쪽/왼쪽 끝에 붙어 있다.
    CGFloat w = self.bounds.size.width > 1.0 ? self.bounds.size.width : 48.0;
    return CGRectMake(_on ? (w - 25.0) : 3.0, 3.0, 22.0, 22.0);
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat h = self.bounds.size.height > 1.0 ? self.bounds.size.height : 28.0;
    _track.frame = self.bounds;
    _track.cornerRadius = h / 2.0;
    _knob.frame = [self knobFrame];
    self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:self.bounds cornerRadius:h / 2.0].CGPath;
}
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    return (point.x >= -10.0 && point.x <= self.bounds.size.width + 10.0 &&
            point.y >= -8.0 && point.y <= self.bounds.size.height + 8.0);
}
- (void)refreshTrack {
    if (_on) {
        _track.colors = @[(__bridge id)_colA.CGColor, (__bridge id)_colB.CGColor];
        _track.locations = nil;
        self.layer.shadowColor = _glowCol.CGColor;
        self.layer.shadowOpacity = 0.60;
        self.accessibilityValue = @"켜짐";
    } else {
        UIColor *off = [UIColor colorWithWhite:1.0 alpha:0.18];
        _track.colors = @[(__bridge id)off.CGColor, (__bridge id)off.CGColor];
        _track.locations = nil;
        self.layer.shadowOpacity = 0.0;
        self.accessibilityValue = @"꺼짐";
    }
}
- (void)setOn:(BOOL)on animated:(BOOL)animated {
    if (_on == on) return;
    _on = on;
    if (animated) {
        [UIView animateWithDuration:0.24 delay:0.0 usingSpringWithDamping:0.72 initialSpringVelocity:0.6
                            options:UIViewAnimationOptionBeginFromCurrentState animations:^{
            self->_knob.frame = [self knobFrame];
        } completion:nil];
        [VNTxn() begin];
        [VNTxn() setAnimationDuration:0.24];
        [self refreshTrack];
        [VNTxn() commit];
    } else {
        [VNTxn() begin];
        [VNTxn() setDisableActions:YES];
        [self refreshTrack];
        [VNTxn() commit];
        _knob.frame = [self knobFrame];
    }
}
- (void)setOn:(BOOL)on { [self setOn:on animated:NO]; }
- (void)vnSwitchTapped {
    [self setOn:!_on animated:YES];
    VNLightHaptic();
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}
- (void)setOnColorA:(UIColor *)a colorB:(UIColor *)b glow:(UIColor *)glow {
    _colA = a; _colB = b; _glowCol = glow;
    [self refreshTrack];
}
@end

@interface VNThemeCell : UIControl
@property (nonatomic, strong) VNSwatchDotView *dot;
@property (nonatomic, strong) UILabel *nameLabel;
- (instancetype)initWithTheme:(VNTheme *)theme;
- (void)setActive:(BOOL)active;
@end

@implementation VNThemeCell
- (instancetype)initWithTheme:(VNTheme *)theme {
    self = [super initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.layer.cornerRadius = 12.0;
        self.layer.borderWidth = 1.0;
        self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.08].CGColor;
        self.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.05];
        _dot = [[VNSwatchDotView alloc] initWithFrame:CGRectMake(0.0, 0.0, 14.0, 14.0)];
        _dot.translatesAutoresizingMaskIntoConstraints = NO;
        [_dot setColors:theme.swatch conic:theme.swatchConic];
        _nameLabel = [[UILabel alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
        _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _nameLabel.text = theme.shortName;
        _nameLabel.font = [UIFont systemFontOfSize:10.0 weight:UIFontWeightBold];
        _nameLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.78];
        _nameLabel.textAlignment = NSTextAlignmentCenter;
        _nameLabel.userInteractionEnabled = NO;
        UIStackView *v = [[UIStackView alloc] initWithArrangedSubviews:@[_dot, _nameLabel]];
        v.translatesAutoresizingMaskIntoConstraints = NO;
        v.axis = UILayoutConstraintAxisVertical;
        v.alignment = UIStackViewAlignmentCenter;
        v.spacing = 4.0;
        v.userInteractionEnabled = NO;
        [self addSubview:v];
        [NSLayoutConstraint activateConstraints:@[
            [_dot.widthAnchor constraintEqualToConstant:14.0],
            [_dot.heightAnchor constraintEqualToConstant:14.0],
            [v.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [v.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [self.heightAnchor constraintEqualToConstant:44.0],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        self.accessibilityLabel = theme.fullName;
    }
    return self;
}
- (void)setActive:(BOOL)active {
    self.layer.borderColor = (active ? [UIColor colorWithWhite:1.0 alpha:0.75] : [UIColor colorWithWhite:1.0 alpha:0.08]).CGColor;
    self.backgroundColor = active ? [UIColor colorWithWhite:1.0 alpha:0.18] : [UIColor colorWithWhite:1.0 alpha:0.05];
    self.nameLabel.textColor = active ? [UIColor whiteColor] : [UIColor colorWithWhite:1.0 alpha:0.78];
    self.accessibilityValue = active ? @"선택됨" : @"";
}
- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.75 : 1.0;
}
@end

@interface VNPillControl : UIControl
@property (nonatomic, strong) UILabel *label;
@property (nonatomic, strong) VNSwatchDotView *dot;
- (instancetype)initWithTitle:(NSString *)title showsDot:(BOOL)showsDot;
- (void)setOpenStyle:(BOOL)open;
@end

@implementation VNPillControl {
    BOOL _showsDot;
}
- (instancetype)initWithTitle:(NSString *)title showsDot:(BOOL)showsDot {
    self = [super initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        _showsDot = showsDot;
        self.layer.cornerRadius = 16.0;
        self.layer.borderWidth = 1.0;
        self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
        self.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.11];
        _label = [[UILabel alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
        _label.text = title;
        _label.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightBold];
        _label.textColor = [UIColor colorWithWhite:1.0 alpha:0.92];
        _label.userInteractionEnabled = NO;
        [self addSubview:_label];
        if (showsDot) {
            _dot = [[VNSwatchDotView alloc] initWithFrame:CGRectMake(0.0, 0.0, 10.0, 10.0)];
            [self addSubview:_dot];
        }
        self.accessibilityLabel = @"테마 선택";
        self.accessibilityTraits = UIAccessibilityTraitButton;
    }
    return self;
}
- (CGSize)intrinsicContentSize {
    CGSize ts = [_label sizeThatFits:CGSizeMake(400.0, 20.0)];
    CGFloat w = 9.0 + (_showsDot ? 16.0 : 0.0) + ts.width + 11.0;
    return CGSizeMake(ceil(w), 32.0);
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat h = self.bounds.size.height;
    CGFloat x = 9.0;
    if (_showsDot && _dot) {
        _dot.frame = CGRectMake(x, (h - 10.0) / 2.0, 10.0, 10.0);
        x += 16.0;
    }
    CGSize ts = [_label sizeThatFits:CGSizeMake(400.0, h)];
    _label.frame = CGRectMake(x, (h - ts.height) / 2.0, ts.width, ts.height);
}
- (void)setOpenStyle:(BOOL)open {
    self.backgroundColor = [UIColor colorWithWhite:1.0 alpha:open ? 0.24 : 0.11];
    self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:open ? 0.45 : 0.22].CGColor;
    self.accessibilityValue = open ? @"서랍 열림" : @"서랍 닫힘";
}
- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.65 : 1.0;
}
@end

@interface VNSettingRowView : UIView
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@property (nonatomic, strong) VNGlassSwitch *sw;
@end

@implementation VNSettingRowView
- (instancetype)initWithTitle:(NSString *)title detail:(NSString *)detail hasSwitch:(BOOL)hasSwitch {
    self = [super initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.layer.cornerRadius = 16.0;
        self.layer.borderWidth = 1.0;
        self.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
        self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
        _titleLabel = [[UILabel alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _titleLabel.text = title;
        _titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightBold];
        _titleLabel.textColor = [UIColor whiteColor];
        _titleLabel.numberOfLines = 0;
        _detailLabel = [[UILabel alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
        _detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _detailLabel.text = detail;
        _detailLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightRegular];
        _detailLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.62];
        _detailLabel.numberOfLines = 0;
        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _detailLabel]];
        text.translatesAutoresizingMaskIntoConstraints = NO;
        text.axis = UILayoutConstraintAxisVertical;
        text.alignment = UIStackViewAlignmentFill;
        text.spacing = 2.0;
        [self addSubview:text];
        NSMutableArray *cs = [NSMutableArray array];
        [cs addObject:[text.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:12.0]];
        [cs addObject:[text.topAnchor constraintEqualToAnchor:self.topAnchor constant:10.0]];
        [cs addObject:[text.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-10.0]];
        if (hasSwitch) {
            _sw = [[VNGlassSwitch alloc] initWithFrame:CGRectMake(0.0, 0.0, 48.0, 28.0)];
            _sw.translatesAutoresizingMaskIntoConstraints = NO;
            // (Undo 1.2.1) 스위치가 가로로 늘어나던 버그 수정 — 고정 48×28pt + 허깅/압축저항 Required.
            //   (1.2 는 폭·높이 제약이 없어 짧은 라벨 행에서 트랙만 100~160pt 로 늘어나고 노브가 왼쪽에 남았다.)
            [_sw setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [_sw setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
            [_sw setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [_sw setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
            [self addSubview:_sw];
            [cs addObject:[_sw.widthAnchor constraintEqualToConstant:48.0]];
            [cs addObject:[_sw.heightAnchor constraintEqualToConstant:28.0]];
            [cs addObject:[_sw.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-12.0]];
            [cs addObject:[_sw.centerYAnchor constraintEqualToAnchor:self.centerYAnchor]];
            [cs addObject:[text.trailingAnchor constraintEqualToAnchor:_sw.leadingAnchor constant:-10.0]];
        } else {
            [cs addObject:[text.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-12.0]];
        }
        [cs addObject:[self.heightAnchor constraintGreaterThanOrEqualToConstant:52.0]];
        [NSLayoutConstraint activateConstraints:cs];
    }
    return self;
}
@end

#pragma mark - 3-c) 설정 뷰컨트롤러 (다크 글라스 팝업)

// (Undo 1.2.2) 카드 전용 3D 무대 뷰.
//   Undo 1.2.1 은 self.view.layer 에 sublayerTransform(m34) 을 걸어, self.view 의 형제 레이어인 blurView 까지
//   같은 3D 공간(z=0)에 들어가 카드가 회전하는 동안 blurView 가 카드를 대각선으로 가르고(f_06) 삼켜 버렸다(f_07).
//   카드는 이 투명 무대 안에만 두고 원근은 무대 레이어에만 건다.
//   무대는 화면 전체를 덮되 카드 바깥 터치는 통과(hitTest nil)시켜 배경 탭 닫기·터치가 막히지 않게 한다.
@interface VNCardStageView : UIView
@end

@implementation VNCardStageView

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return (hit == self) ? nil : hit;
}

@end

// (Undo 1.2.3) iOS 26+ UIScrollView 시스템 스크롤 엣지 이펙트(UIScrollEdgeEffect) 비활성화.
//   iOS 26 부터 UIScrollView 는 가장자리에 닿는 콘텐츠를 자동으로 블러·딤 처리한다(상·하·좌·우 4개).
//   이 설정 카드의 스크롤 뷰는 헤더/푸터와 분리돼 있어 시스템 엣지 이펙트가 불필요한데, 첫 섹션 헤더("보호"→"기능")가
//   스크롤 뷰 상단 가장자리에 걸려 흐릿하게 번지고(하단 안내 문구도 번짐) 닫힘 애니메이션으로 카드에 transform 이 걸리면
//   엣지 이펙트가 그려지지 않아 "닫힐 때만 글자가 보이던"(f_35) 현상이 있었다.
//   SDK 헤더 없이 respondsToSelector 로 존재를 확인하고 setHidden:YES 를 보낸다(iOS 26 미만에서는 no-op).
@interface VNScrollEdgeEffectProxy : NSObject
- (void)setHidden:(BOOL)hidden;
@end

@interface VNScrollViewEdgeLookup : NSObject
- (id)topEdgeEffect;
- (id)bottomEdgeEffect;
- (id)leftEdgeEffect;
- (id)rightEdgeEffect;
@end

static void VNHideScrollEdgeEffect(id eff) {
    if (!eff) return;
    if ([eff respondsToSelector:@selector(setHidden:)]) {
        [(VNScrollEdgeEffectProxy *)eff setHidden:YES];
    }
}

static void VNDisableScrollEdgeEffects(UIScrollView *sv) {
    if (!sv) return;
    if (![sv respondsToSelector:@selector(topEdgeEffect)]) return;   // iOS 26 미만
    VNScrollViewEdgeLookup *lookup = (VNScrollViewEdgeLookup *)sv;
    VNHideScrollEdgeEffect([lookup topEdgeEffect]);
    VNHideScrollEdgeEffect([lookup bottomEdgeEffect]);
    VNHideScrollEdgeEffect([lookup leftEdgeEffect]);
    VNHideScrollEdgeEffect([lookup rightEdgeEffect]);
}

@interface VNSettingsViewController : UIViewController <UIGestureRecognizerDelegate>
@property (nonatomic, strong) UIView *cardStageView;           // (Undo 1.2.2) 카드 전용 투명 3D 무대 (blurView·ambient·burst 와 형제)
@property (nonatomic, strong) UIView *cardShadowView;          // 젤리 팝 애니메이션 대상 (_cardStageView 안)
@property (nonatomic, strong) UIVisualEffectView *blurView;    // 배경 블러
- (BOOL)wantsFlipEntrance;
- (void)triggerOpenBurstIfNeeded;
- (void)resetCardStageTransform;
@end

@implementation VNSettingsViewController {
    UIView *_shellView;
    UIView *_innerView;
    CAGradientLayer *_borderLayer;
    CAGradientLayer *_innerBgLayer;

    UIView *_fxHost;
    NSMutableArray *_starLayers;
    CAReplicatorLayer *_scanReplicator;
    CALayer *_scanLine;
    CAGradientLayer *_scanBand;
    NSMutableArray *_blobLayers;
    CAGradientLayer *_chromeLayer;

    UIView *_sheenHost;
    CAGradientLayer *_sheenLayer;

    UIView *_holoHost;
    CAGradientLayer *_holoGlareLayer;
    CGFloat _glareX;
    CGFloat _glareY;

    UIView *_ambientHost;
    CAGradientLayer *_ambientLayer;

    UIView *_burstHost;
    NSInteger _burstToken;

    UIView *_headerView;
    UIView *_brandDot;
    UILabel *_brandLabel;
    VNPillControl *_headThemeBtn;
    VNSwatchDotView *_headSwatch;
    UIButton *_closeButton;

    UIView *_drawerHost;
    NSLayoutConstraint *_drawerHeight;
    NSMutableArray *_drawerCells;
    BOOL _drawerOpen;

    UIScrollView *_scrollView;
    UIStackView *_stack;
    NSMutableArray *_rows;
    NSMutableArray *_switches;

    UIView *_footerView;
    UIView *_cycleBox;
    UIButton *_cyclePrevBtn;
    UIButton *_cycleNextBtn;
    UIButton *_cycleNameBtn;
    NSLayoutConstraint *_cycleNameWidth;

    UIPanGestureRecognizer *_tiltPan;
    NSInteger _themeIndex;
    BOOL _didOpenBurst;
    CGSize _lastFxSize;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Undo";
    self.view.backgroundColor = [UIColor clearColor];
    self.view.opaque = NO;

    // 저장된 테마 불러오기 (클론 번들별 NSUserDefaults · 기본: space 스페이스 워프)
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:kKeyPopupTheme];
    _themeIndex = saved.length ? VNThemeIndexOfKey(saved) : VN_POPUP_THEME_DEFAULT_INDEX;

    _rows = [NSMutableArray array];
    _switches = [NSMutableArray array];
    _drawerCells = [NSMutableArray array];
    _glareX = 0.5;
    _glareY = 0.4;
    _lastFxSize = CGSizeMake(0.0, 0.0);

    // 배경: 어두운 두꺼운 재질 블러 + 살짝 딤
    UIBlurEffect *blurEffect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterialDark];
    self.blurView = [[UIVisualEffectView alloc] initWithEffect:blurEffect];
    self.blurView.translatesAutoresizingMaskIntoConstraints = NO;
    self.blurView.alpha = 0.0;
    self.blurView.userInteractionEnabled = YES;
    self.blurView.contentView.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.25];
    // (Undo 1.2.2) 배경 레이어는 카드 무대보다 항상 아래 — 깊이 정렬과 무관하게 zPosition 으로 고정.
    self.blurView.layer.zPosition = -500.0;
    [self.view addSubview:self.blurView];
    [NSLayoutConstraint activateConstraints:@[
        [self.blurView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.blurView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.blurView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.blurView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
    UITapGestureRecognizer *bgTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(backdropTapped:)];
    bgTap.cancelsTouchesInView = NO;
    [self.blurView addGestureRecognizer:bgTap];

    // 카드 뒤 앰비언트 글로우 (테마색)
    _ambientHost = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    _ambientHost.translatesAutoresizingMaskIntoConstraints = NO;
    _ambientHost.userInteractionEnabled = NO;
    _ambientHost.backgroundColor = [UIColor clearColor];
    _ambientHost.layer.zPosition = -200.0;                      // (Undo 1.2.2) blurView 위, 카드 무대 아래
    [self.view addSubview:_ambientHost];
    _ambientLayer = VNNewGradientLayer();
    _ambientLayer.type = VNGradRadial();
    _ambientLayer.startPoint = CGPointMake(0.5, 0.5);
    _ambientLayer.endPoint = CGPointMake(1.0, 1.0);
    _ambientLayer.locations = @[@0.0, @0.5, @1.0];
    [_ambientHost.layer addSublayer:_ambientLayer];

    // (Undo 1.2.2) 카드 전용 3D 무대 — blurView(z -500)·앰비언트(z -200)보다 위, 버스트(z 600)보다 아래.
    //   원근(m34)은 이 무대 레이어에만 건다(VNJellyAnimator). self.view.layer.sublayerTransform 은 항상 identity.
    self.cardStageView = [[VNCardStageView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    self.cardStageView.translatesAutoresizingMaskIntoConstraints = NO;
    self.cardStageView.backgroundColor = [UIColor clearColor];
    self.cardStageView.opaque = NO;
    self.cardStageView.layer.zPosition = 0.0;
    [self.view addSubview:self.cardStageView];
    [NSLayoutConstraint activateConstraints:@[
        [self.cardStageView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.cardStageView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.cardStageView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.cardStageView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    // 그림자 래퍼 + 카드 (젤리 팝 애니메이션 대상 = cardShadowView · 무대의 유일한 자식)
    self.cardShadowView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    self.cardShadowView.translatesAutoresizingMaskIntoConstraints = NO;
    self.cardShadowView.backgroundColor = [UIColor clearColor];
    // (Undo 1.2.3) zPosition 500 → 0. 무대 layer 에 m34 원근(sublayerTransform)이 걸린 상태에서 zPosition 500 은
    //   카드를 1/(1-500/1100)=1.83배로 투영해 열림 내내 확대·클리핑되던 버그(f_06~f_08)의 원인이었다.
    //   무대의 유일한 자식이므로 zPosition 이 필요 없다.
    self.cardShadowView.layer.zPosition = 0.0;
    self.cardShadowView.layer.shadowColor = [UIColor blackColor].CGColor;
    self.cardShadowView.layer.shadowOpacity = 0.55;
    self.cardShadowView.layer.shadowRadius = 28.0;
    self.cardShadowView.layer.shadowOffset = CGSizeMake(0.0, 14.0);
    [self.cardStageView addSubview:self.cardShadowView];

    [NSLayoutConstraint activateConstraints:@[
        [_ambientHost.centerXAnchor constraintEqualToAnchor:self.cardShadowView.centerXAnchor],
        [_ambientHost.centerYAnchor constraintEqualToAnchor:self.cardShadowView.centerYAnchor],
        [_ambientHost.widthAnchor constraintEqualToConstant:420.0],
        [_ambientHost.heightAnchor constraintEqualToConstant:420.0],
    ]];

    _shellView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    _shellView.translatesAutoresizingMaskIntoConstraints = NO;
    _shellView.backgroundColor = [UIColor blackColor];
    _shellView.layer.cornerRadius = 28.0;
    _shellView.layer.masksToBounds = YES;
    [self.cardShadowView addSubview:_shellView];

    _borderLayer = VNNewGradientLayer();
    _borderLayer.type = VNGradAxial();
    [_shellView.layer addSublayer:_borderLayer];

    _innerView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    _innerView.translatesAutoresizingMaskIntoConstraints = NO;
    _innerView.backgroundColor = [UIColor clearColor];
    _innerView.opaque = NO;
    _innerView.layer.cornerRadius = 26.0;
    _innerView.layer.masksToBounds = YES;
    [_shellView addSubview:_innerView];

    _innerBgLayer = VNNewGradientLayer();
    _innerBgLayer.type = VNGradAxial();
    [_innerView.layer addSublayer:_innerBgLayer];

    _fxHost = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    _fxHost.translatesAutoresizingMaskIntoConstraints = NO;
    _fxHost.backgroundColor = [UIColor clearColor];
    _fxHost.userInteractionEnabled = NO;
    _fxHost.clipsToBounds = YES;
    [_innerView addSubview:_fxHost];

    _sheenHost = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    _sheenHost.translatesAutoresizingMaskIntoConstraints = NO;
    _sheenHost.backgroundColor = [UIColor clearColor];
    _sheenHost.userInteractionEnabled = NO;
    _sheenHost.clipsToBounds = YES;
    [_innerView addSubview:_sheenHost];
    _sheenLayer = VNNewGradientLayer();
    _sheenLayer.type = VNGradAxial();
    _sheenLayer.startPoint = CGPointMake(0.0, 0.5);
    _sheenLayer.endPoint = CGPointMake(1.0, 0.5);
    _sheenLayer.colors = @[(__bridge id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
                           (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.22].CGColor,
                           (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor];
    _sheenLayer.locations = @[@0.0, @0.5, @1.0];
    [_sheenHost.layer addSublayer:_sheenLayer];

    _holoHost = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    _holoHost.translatesAutoresizingMaskIntoConstraints = NO;
    _holoHost.backgroundColor = [UIColor clearColor];
    _holoHost.userInteractionEnabled = NO;
    _holoHost.clipsToBounds = YES;
    _holoHost.hidden = YES;
    [_innerView addSubview:_holoHost];
    _holoGlareLayer = VNNewGradientLayer();
    _holoGlareLayer.type = VNGradRadial();
    _holoGlareLayer.colors = @[(__bridge id)[UIColor colorWithWhite:1.0 alpha:0.45].CGColor,
                               (__bridge id)VNHexColor(0x82dcff, 0.18).CGColor,
                               (__bridge id)VNHexColor(0xff78dc, 0.14).CGColor,
                               (__bridge id)[UIColor clearColor].CGColor];
    _holoGlareLayer.locations = @[@0.0, @0.28, @0.52, @0.72];
    [_holoHost.layer addSublayer:_holoGlareLayer];

    NSMutableArray *pins = [NSMutableArray array];
    for (UIView *v in @[_fxHost, _sheenHost, _holoHost]) {
        [pins addObject:[v.topAnchor constraintEqualToAnchor:_innerView.topAnchor]];
        [pins addObject:[v.leadingAnchor constraintEqualToAnchor:_innerView.leadingAnchor]];
        [pins addObject:[v.trailingAnchor constraintEqualToAnchor:_innerView.trailingAnchor]];
        [pins addObject:[v.bottomAnchor constraintEqualToAnchor:_innerView.bottomAnchor]];
    }
    [NSLayoutConstraint activateConstraints:pins];

    // ── 헤더: U 로고 배지 + 테마/× 버튼 (Undo 1.2.2 — 상단 미니멀: 버전 제목·테마 부제목 제거, U 배지만)
    _headerView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    _headerView.translatesAutoresizingMaskIntoConstraints = NO;
    _headerView.backgroundColor = [UIColor clearColor];
    [_innerView addSubview:_headerView];

    _brandDot = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    _brandDot.translatesAutoresizingMaskIntoConstraints = NO;
    _brandDot.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    _brandDot.layer.cornerRadius = 12.0;
    _brandDot.layer.borderWidth = 1.0;
    _brandDot.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
    [_headerView addSubview:_brandDot];

    _brandLabel = [[UILabel alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    _brandLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _brandLabel.text = @"U";
    _brandLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightHeavy];
    _brandLabel.textColor = [UIColor whiteColor];
    _brandLabel.textAlignment = NSTextAlignmentCenter;
    [_brandDot addSubview:_brandLabel];

    _closeButton = [UIButton buttonWithType:UIButtonTypeCustom];
    _closeButton.translatesAutoresizingMaskIntoConstraints = NO;
    _closeButton.layer.cornerRadius = 16.0;
    _closeButton.layer.borderWidth = 1.0;
    _closeButton.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.15].CGColor;
    _closeButton.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    [_closeButton setTitle:@"×" forState:UIControlStateNormal];
    [_closeButton setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.82] forState:UIControlStateNormal];
    _closeButton.titleLabel.font = [UIFont systemFontOfSize:19.0 weight:UIFontWeightMedium];
    _closeButton.accessibilityLabel = @"닫기";
    [_closeButton addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    [_headerView addSubview:_closeButton];

    _headThemeBtn = [[VNPillControl alloc] initWithTitle:@"테마" showsDot:YES];
    _headSwatch = _headThemeBtn.dot;
    [_headThemeBtn addTarget:self action:@selector(headThemeTapped) forControlEvents:UIControlEventTouchUpInside];
    [_headerView addSubview:_headThemeBtn];

    [NSLayoutConstraint activateConstraints:@[
        [_headerView.topAnchor constraintEqualToAnchor:_innerView.topAnchor constant:16.0],
        [_headerView.leadingAnchor constraintEqualToAnchor:_innerView.leadingAnchor constant:18.0],
        [_headerView.trailingAnchor constraintEqualToAnchor:_innerView.trailingAnchor constant:-18.0],
        [_headerView.heightAnchor constraintEqualToConstant:44.0],

        [_brandDot.leadingAnchor constraintEqualToAnchor:_headerView.leadingAnchor],
        [_brandDot.centerYAnchor constraintEqualToAnchor:_headerView.centerYAnchor],
        [_brandDot.widthAnchor constraintEqualToConstant:34.0],
        [_brandDot.heightAnchor constraintEqualToConstant:34.0],
        [_brandLabel.centerXAnchor constraintEqualToAnchor:_brandDot.centerXAnchor],
        [_brandLabel.centerYAnchor constraintEqualToAnchor:_brandDot.centerYAnchor],

        [_closeButton.trailingAnchor constraintEqualToAnchor:_headerView.trailingAnchor],
        [_closeButton.centerYAnchor constraintEqualToAnchor:_headerView.centerYAnchor],
        [_closeButton.widthAnchor constraintEqualToConstant:32.0],
        [_closeButton.heightAnchor constraintEqualToConstant:32.0],

        [_headThemeBtn.trailingAnchor constraintEqualToAnchor:_closeButton.leadingAnchor constant:-7.0],
        [_headThemeBtn.centerYAnchor constraintEqualToAnchor:_headerView.centerYAnchor],
        [_headThemeBtn.heightAnchor constraintEqualToConstant:32.0],
    ]];

    // ── 테마 서랍 (헤더 아래 접히는 5열×2행 스와치 그리드)
    _drawerHost = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    _drawerHost.translatesAutoresizingMaskIntoConstraints = NO;
    _drawerHost.backgroundColor = [UIColor clearColor];
    _drawerHost.clipsToBounds = YES;
    _drawerHost.alpha = 0.0;
    [_innerView addSubview:_drawerHost];
    _drawerHeight = [_drawerHost.heightAnchor constraintEqualToConstant:0.0];

    UIView *grid = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    grid.translatesAutoresizingMaskIntoConstraints = NO;
    grid.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.34];
    grid.layer.cornerRadius = 16.0;
    grid.layer.borderWidth = 1.0;
    grid.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
    [_drawerHost addSubview:grid];

    NSArray *themes = VNThemes();
    UIStackView *rowA = [[UIStackView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    rowA.translatesAutoresizingMaskIntoConstraints = NO;
    rowA.axis = UILayoutConstraintAxisHorizontal;
    rowA.distribution = UIStackViewDistributionFillEqually;
    rowA.alignment = UIStackViewAlignmentFill;
    rowA.spacing = 6.0;
    UIStackView *rowB = [[UIStackView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    rowB.translatesAutoresizingMaskIntoConstraints = NO;
    rowB.axis = UILayoutConstraintAxisHorizontal;
    rowB.distribution = UIStackViewDistributionFillEqually;
    rowB.alignment = UIStackViewAlignmentFill;
    rowB.spacing = 6.0;
    for (NSInteger i = 0; i < (NSInteger)themes.count; i++) {
        VNTheme *t = themes[i];
        VNThemeCell *cell = [[VNThemeCell alloc] initWithTheme:t];
        cell.tag = i;
        [cell addTarget:self action:@selector(themeCellTapped:) forControlEvents:UIControlEventTouchUpInside];
        [_drawerCells addObject:cell];
        if (i < 5) [rowA addArrangedSubview:cell];
        else [rowB addArrangedSubview:cell];
    }
    UIStackView *gridStack = [[UIStackView alloc] initWithArrangedSubviews:@[rowA, rowB]];
    gridStack.translatesAutoresizingMaskIntoConstraints = NO;
    gridStack.axis = UILayoutConstraintAxisVertical;
    gridStack.alignment = UIStackViewAlignmentFill;
    gridStack.distribution = UIStackViewDistributionFillEqually;
    gridStack.spacing = 6.0;
    [grid addSubview:gridStack];

    [NSLayoutConstraint activateConstraints:@[
        _drawerHeight,
        [_drawerHost.topAnchor constraintEqualToAnchor:_headerView.bottomAnchor constant:2.0],
        [_drawerHost.leadingAnchor constraintEqualToAnchor:_innerView.leadingAnchor constant:18.0],
        [_drawerHost.trailingAnchor constraintEqualToAnchor:_innerView.trailingAnchor constant:-18.0],

        [grid.topAnchor constraintEqualToAnchor:_drawerHost.topAnchor constant:4.0],
        [grid.leadingAnchor constraintEqualToAnchor:_drawerHost.leadingAnchor],
        [grid.trailingAnchor constraintEqualToAnchor:_drawerHost.trailingAnchor],
        [grid.heightAnchor constraintEqualToConstant:110.0],

        [gridStack.topAnchor constraintEqualToAnchor:grid.topAnchor constant:8.0],
        [gridStack.leadingAnchor constraintEqualToAnchor:grid.leadingAnchor constant:8.0],
        [gridStack.trailingAnchor constraintEqualToAnchor:grid.trailingAnchor constant:-8.0],
        [gridStack.bottomAnchor constraintEqualToAnchor:grid.bottomAnchor constant:-8.0],
    ]];

    // ── 스크롤 설정 목록 (기존 토글·안내 행 전부 유지)
    _scrollView = [[UIScrollView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    _scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    _scrollView.backgroundColor = [UIColor clearColor];
    _scrollView.showsVerticalScrollIndicator = YES;
    _scrollView.indicatorStyle = UIScrollViewIndicatorStyleWhite;
    _scrollView.alwaysBounceVertical = YES;
    _scrollView.delaysContentTouches = NO;
    _scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    // (Undo 1.2.3) iOS 26+ 스크롤 엣지 이펙트 비활성화 — 첫 섹션 헤더가 상단 가장자리에서 흐려지던 문제 해결
    VNDisableScrollEdgeEffects(_scrollView);
    [_innerView addSubview:_scrollView];

    _stack = [[UIStackView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    _stack.translatesAutoresizingMaskIntoConstraints = NO;
    _stack.axis = UILayoutConstraintAxisVertical;
    _stack.alignment = UIStackViewAlignmentFill;
    _stack.spacing = 8.0;
    [_scrollView addSubview:_stack];

    [NSLayoutConstraint activateConstraints:@[
        [_scrollView.topAnchor constraintEqualToAnchor:_drawerHost.bottomAnchor constant:2.0],
        [_scrollView.leadingAnchor constraintEqualToAnchor:_innerView.leadingAnchor constant:18.0],
        [_scrollView.trailingAnchor constraintEqualToAnchor:_innerView.trailingAnchor constant:-18.0],
        [_stack.topAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.topAnchor constant:2.0],
        [_stack.leadingAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.leadingAnchor],
        [_stack.trailingAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.trailingAnchor],
        [_stack.bottomAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.bottomAnchor constant:-8.0],
        [_stack.widthAnchor constraintEqualToAnchor:_scrollView.frameLayoutGuide.widthAnchor],
    ]];

    // 기능
    UIView *h0 = [self sectionHeader:@"기능"];
    [_stack addArrangedSubview:h0];
    [self addSwitchRowTitle:@"광고 숨김"
                     detail:@"채팅목록·친구피드 광고를 불러오지 않습니다"
                         on:VNBool(kKeyAdsHidden, YES)
                        tag:100
                     action:@selector(adsChanged:)];
    [self addSwitchRowTitle:@"삭제된 메시지 보기"
                     detail:@"상대가 삭제한 텍스트·사진·동영상을 원문 그대로 표시"
                         on:VNBool(kKeyProjection, YES)
                        tag:101
                     action:@selector(projectionChanged:)];
    [self addSwitchRowTitle:@"삭제된 메시지 [삭제됨] 표시"
                     detail:@"상대가 삭제한 텍스트 메시지 앞에 [삭제됨] 표시 (일반채팅은 복호화 후 적용)"
                         on:VNBool(kKeyBadge, YES)
                        tag:102
                     action:@selector(badgeChanged:)];
    UIView *f0 = [self sectionFooter:@"광고 숨김과 삭제 메시지 표시 설정은 앱을 완전히 종료했다가 다시 켜야 적용됩니다."];
    [_stack addArrangedSubview:f0];
    [_stack setCustomSpacing:12.0 afterView:f0];

    // 제스처
    UIView *h1 = [self sectionHeader:@"제스처"];
    [_stack addArrangedSubview:h1];
    [self addSwitchRowTitle:@"흔들어서 메뉴 열기"
                     detail:@"기기를 흔들면 이 화면이 열립니다"
                         on:VNBool(kKeyShakeMenu, YES)
                        tag:103
                     action:@selector(shakeChanged:)];
    [self addSwitchRowTitle:@"진동 피드백"
                     detail:@"흔들었을 때 짧게 진동"
                         on:VNBool(kKeyHaptics, YES)
                        tag:104
                     action:@selector(hapticsChanged:)];
    [self addInfoRowTitle:@"상단 길게 누르기 · 세 손가락 두 번 탭"
                   detail:@"화면 상단(110pt)을 0.6초 길게 누르거나 세 손가락을 두 번 탭하면 열립니다"];
    UIView *f1 = [self sectionFooter:@"카카오톡 화면 아무 곳에서나 기기를 흔들면 이 메뉴가 열립니다. 상단 길게 누르기·세 손가락 두 번 탭은 흔들기 설정을 꺼도 사용할 수 있습니다."];
    [_stack addArrangedSubview:f1];
    [_stack setCustomSpacing:12.0 afterView:f1];

    // 정보
    UIView *h2 = [self sectionHeader:@"정보"];
    [_stack addArrangedSubview:h2];
    [self addInfoRowTitle:@"버전" detail:@"Undo 1.2.4 (Fast)"];
    [self addInfoRowTitle:@"적용 중인 패치" detail:@"MultiKaTalkFix · Undo(SQL 투영) · 삭제메시지 바이너리 패치"];

    // ── 푸터: Fast · v26.11.2 | ‹ 테마명 › 순환 스위처
    _footerView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    _footerView.translatesAutoresizingMaskIntoConstraints = NO;
    _footerView.backgroundColor = [UIColor clearColor];
    [_innerView addSubview:_footerView];

    UILabel *fastLabel = [[UILabel alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    fastLabel.translatesAutoresizingMaskIntoConstraints = NO;
    fastLabel.text = @"Fast · v26.11.2";
    fastLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightRegular];
    fastLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.58];
    [_footerView addSubview:fastLabel];

    _cycleBox = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    _cycleBox.translatesAutoresizingMaskIntoConstraints = NO;
    _cycleBox.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    _cycleBox.layer.cornerRadius = 14.0;
    _cycleBox.layer.borderWidth = 1.0;
    _cycleBox.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
    [_footerView addSubview:_cycleBox];

    _cyclePrevBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    _cyclePrevBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [_cyclePrevBtn setTitle:@"‹" forState:UIControlStateNormal];
    [_cyclePrevBtn setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.88] forState:UIControlStateNormal];
    _cyclePrevBtn.titleLabel.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightMedium];
    _cyclePrevBtn.accessibilityLabel = @"이전 테마";
    [_cyclePrevBtn addTarget:self action:@selector(prevTapped) forControlEvents:UIControlEventTouchUpInside];

    _cycleNameBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    _cycleNameBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [_cycleNameBtn setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.92] forState:UIControlStateNormal];
    _cycleNameBtn.titleLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightBold];
    _cycleNameBtn.accessibilityLabel = @"테마 바꾸기";
    [_cycleNameBtn addTarget:self action:@selector(nameTapped) forControlEvents:UIControlEventTouchUpInside];

    _cycleNextBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    _cycleNextBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [_cycleNextBtn setTitle:@"›" forState:UIControlStateNormal];
    [_cycleNextBtn setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.88] forState:UIControlStateNormal];
    _cycleNextBtn.titleLabel.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightMedium];
    _cycleNextBtn.accessibilityLabel = @"다음 테마";
    [_cycleNextBtn addTarget:self action:@selector(nextTapped) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *cycleStack = [[UIStackView alloc] initWithArrangedSubviews:@[_cyclePrevBtn, _cycleNameBtn, _cycleNextBtn]];
    cycleStack.translatesAutoresizingMaskIntoConstraints = NO;
    cycleStack.axis = UILayoutConstraintAxisHorizontal;
    cycleStack.alignment = UIStackViewAlignmentCenter;
    cycleStack.spacing = 0.0;
    [_cycleBox addSubview:cycleStack];

    _cycleNameWidth = [_cycleNameBtn.widthAnchor constraintEqualToConstant:56.0];

    [NSLayoutConstraint activateConstraints:@[
        [_footerView.leadingAnchor constraintEqualToAnchor:_innerView.leadingAnchor constant:18.0],
        [_footerView.trailingAnchor constraintEqualToAnchor:_innerView.trailingAnchor constant:-18.0],
        [_footerView.bottomAnchor constraintEqualToAnchor:_innerView.bottomAnchor constant:-12.0],
        [_footerView.heightAnchor constraintEqualToConstant:28.0],

        [_scrollView.bottomAnchor constraintEqualToAnchor:_footerView.topAnchor constant:-6.0],

        [fastLabel.leadingAnchor constraintEqualToAnchor:_footerView.leadingAnchor constant:2.0],
        [fastLabel.centerYAnchor constraintEqualToAnchor:_footerView.centerYAnchor],

        [_cycleBox.trailingAnchor constraintEqualToAnchor:_footerView.trailingAnchor],
        [_cycleBox.centerYAnchor constraintEqualToAnchor:_footerView.centerYAnchor],
        [_cycleBox.heightAnchor constraintEqualToConstant:28.0],

        [cycleStack.leadingAnchor constraintEqualToAnchor:_cycleBox.leadingAnchor constant:3.0],
        [cycleStack.trailingAnchor constraintEqualToAnchor:_cycleBox.trailingAnchor constant:-3.0],
        [cycleStack.topAnchor constraintEqualToAnchor:_cycleBox.topAnchor],
        [cycleStack.bottomAnchor constraintEqualToAnchor:_cycleBox.bottomAnchor],

        [_cyclePrevBtn.widthAnchor constraintEqualToConstant:26.0],
        [_cyclePrevBtn.heightAnchor constraintEqualToConstant:26.0],
        [_cycleNextBtn.widthAnchor constraintEqualToConstant:26.0],
        [_cycleNextBtn.heightAnchor constraintEqualToConstant:26.0],
        [_cycleNameBtn.heightAnchor constraintEqualToConstant:26.0],
        _cycleNameWidth,
    ]];

    // ── 카드 크기·위치 제약 (기존 Undo 1.1 과 동일: 폭 350 · 높이 660 · 화면 여백)
    NSLayoutConstraint *prefWidth =
        [NSLayoutConstraint constraintWithItem:self.cardShadowView attribute:NSLayoutAttributeWidth
                                     relatedBy:NSLayoutRelationEqual toItem:nil
                                     attribute:NSLayoutAttributeNotAnAttribute multiplier:1.0 constant:350.0];
    prefWidth.priority = 999.0;
    NSLayoutConstraint *prefHeight =
        [NSLayoutConstraint constraintWithItem:self.cardShadowView attribute:NSLayoutAttributeHeight
                                     relatedBy:NSLayoutRelationEqual toItem:nil
                                     attribute:NSLayoutAttributeNotAnAttribute multiplier:1.0 constant:660.0];
    prefHeight.priority = 750.0;
    [NSLayoutConstraint activateConstraints:@[
        prefWidth, prefHeight,
        [self.cardShadowView.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [self.cardShadowView.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [self.cardShadowView.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.view.leadingAnchor constant:16.0],
        [self.cardShadowView.trailingAnchor constraintLessThanOrEqualToAnchor:self.view.trailingAnchor constant:-16.0],
        [self.cardShadowView.heightAnchor constraintLessThanOrEqualToAnchor:self.view.heightAnchor constant:-100.0],
        [self.cardShadowView.heightAnchor constraintGreaterThanOrEqualToConstant:300.0],

        [_shellView.topAnchor constraintEqualToAnchor:self.cardShadowView.topAnchor],
        [_shellView.leadingAnchor constraintEqualToAnchor:self.cardShadowView.leadingAnchor],
        [_shellView.trailingAnchor constraintEqualToAnchor:self.cardShadowView.trailingAnchor],
        [_shellView.bottomAnchor constraintEqualToAnchor:self.cardShadowView.bottomAnchor],

        [_innerView.topAnchor constraintEqualToAnchor:_shellView.topAnchor constant:2.0],
        [_innerView.leadingAnchor constraintEqualToAnchor:_shellView.leadingAnchor constant:2.0],
        [_innerView.trailingAnchor constraintEqualToAnchor:_shellView.trailingAnchor constant:-2.0],
        [_innerView.bottomAnchor constraintEqualToAnchor:_shellView.bottomAnchor constant:-2.0],
    ]];

    // 파티클 버스트 호스트 (카드 위, 터치 통과)
    _burstHost = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    _burstHost.translatesAutoresizingMaskIntoConstraints = NO;
    _burstHost.backgroundColor = [UIColor clearColor];
    _burstHost.userInteractionEnabled = NO;
    _burstHost.clipsToBounds = NO;                              // (Undo 1.2.2) 파티클을 자르지 않는다 (무대·카드 위 z 600)
    _burstHost.layer.masksToBounds = NO;
    _burstHost.layer.zPosition = 600.0;
    [self.view addSubview:_burstHost];                          // 무대(cardStageView) 다음에 추가 → 깊이 정렬 없이 항상 맨 위
    [NSLayoutConstraint activateConstraints:@[
        [_burstHost.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_burstHost.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_burstHost.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_burstHost.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    // holo 3D 기울이기 팬 (holo 테마에서만 활성)
    _tiltPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleTiltPan:)];
    _tiltPan.delegate = self;
    _tiltPan.maximumNumberOfTouches = 1;
    _tiltPan.cancelsTouchesInView = NO;
    _tiltPan.delaysTouchesBegan = NO;
    _tiltPan.delaysTouchesEnded = NO;
    _tiltPan.enabled = NO;
    [_innerView addGestureRecognizer:_tiltPan];

    // 첫 테마 적용
    [self applyThemeIndex:_themeIndex animated:NO burst:NO haptic:NO];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    // 그림자 패스를 고정해 오프스크린 래스터화(흐림 원인) 없이 선명하게 그린다.
    self.cardShadowView.layer.shadowPath =
        [UIBezierPath bezierPathWithRoundedRect:self.cardShadowView.bounds cornerRadius:28.0].CGPath;
    [self layoutStaticLayers];
    [self layoutBorderLayer];
    CGSize sz = _innerView.bounds.size;
    if (sz.width != _lastFxSize.width || sz.height != _lastFxSize.height) {
        _lastFxSize = sz;
        [self layoutSheenLayer];
        [self layoutFxLayers];
        [self layoutHoloGlareLayer];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // (Undo 1.2.1) 전환 애니메이터가 전환 시작 시점에 이미 예약한다(보통 no-op). 다른 경로로 표시됐을 때의 안전망.
    [self triggerOpenBurstIfNeeded];
}

// (Undo 1.2.1) 첫 열림 파티클 버스트 — 미니앱 시안처럼 카드가 튀어오르는 순간(전환 시작 0.09초 뒤) 터뜨린다.
//   (1.2 는 viewDidAppear 이후 0.12초 — 전환이 끝난 뒤라 카드가 이미 멈춘 다음에 나왔다.)
- (void)triggerOpenBurstIfNeeded {
    if (_didOpenBurst) return;
    _didOpenBurst = YES;
    if ([self currentTheme].burst == VNBurstNone) return;
    __weak typeof(self) ws = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.09 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(ws) s = ws;
        if (!s || (s.view.window == nil && s.view.superview == nil)) return;
        [s spawnBurstForTheme:[s currentTheme]];
    });
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_borderLayer removeAllAnimations];
    [_sheenLayer removeAllAnimations];
    [_fxHost.layer removeAllAnimations];
    _tiltPan.enabled = NO;
}

// (Undo 1.2.2) 카드 무대 원근·카드 변환을 확실히 원복 — 등장/퇴장 완료 후나 화면이 사라질 때 항상 identity.
//   무대 레이어 sublayerTransform 에 m34 가 남으면 정지 상태에서도 원근 변환이 걸려 카드 가장자리가 어긋난다.
- (void)resetCardStageTransform {
    [VNTxn() begin];
    [VNTxn() setDisableActions:YES];
    if (self.cardStageView) self.cardStageView.layer.sublayerTransform = VN3DIdentity();
    if (self.cardShadowView) self.cardShadowView.layer.transform = VN3DIdentity();
    if (self.view) self.view.layer.sublayerTransform = VN3DIdentity();
    [VNTxn() commit];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [self resetCardStageTransform];
}

#pragma mark - 3-c-1) 테마 적용

- (VNTheme *)currentTheme {
    NSArray *ts = VNThemes();
    NSInteger idx = _themeIndex;
    if (idx < 0 || idx >= (NSInteger)ts.count) idx = VN_POPUP_THEME_DEFAULT_INDEX;
    return ts[idx];
}

- (BOOL)wantsFlipEntrance {
    return [self currentTheme].flipIn;
}

- (void)applyThemeIndex:(NSInteger)idx animated:(BOOL)animated burst:(BOOL)burst haptic:(BOOL)haptic {
    NSArray *ts = VNThemes();
    NSInteger n = (NSInteger)ts.count;
    if (n <= 0) return;
    idx = ((idx % n) + n) % n;
    _themeIndex = idx;
    VNTheme *t = ts[idx];
    [[NSUserDefaults standardUserDefaults] setObject:t.key forKey:kKeyPopupTheme];

    // 레이어 색·타입 (animated 면 0.25초 크로스페이드)
    [VNTxn() begin];
    [VNTxn() setAnimationDuration:animated ? 0.25 : 0.0];
    [VNTxn() setDisableActions:!animated];
    [self applyLayerTheme:t];
    [VNTxn() commit];

    // 뷰 색·텍스트
    [UIView animateWithDuration:animated ? 0.22 : 0.0 delay:0.0 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        [self applyViewTheme:t];
    } completion:nil];

    [self rebuildFxForTheme:t];
    [self layoutStaticLayers];
    [self layoutBorderLayer];
    [self restartBorderAnimationsForTheme:t];
    [self layoutFxLayers];
    [self layoutSheenLayer];
    [self layoutHoloGlareLayer];

    if (haptic) VNLightHaptic();
    if (animated) [self playThemePopForTheme:t];
    if (burst && t.burst != VNBurstNone) {
        __weak typeof(self) ws = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.09 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            __strong typeof(ws) s = ws;
            if (!s || (s.view.window == nil && s.view.superview == nil)) return;
            [s spawnBurstForTheme:[s currentTheme]];
        });
    }
}

- (void)applyLayerTheme:(VNTheme *)t {
    // 테두리 그라데이션
    _borderLayer.type = t.borderConic ? VNGradConic() : VNGradAxial();
    _borderLayer.colors = VNCGColors(t.borderColors);
    _borderLayer.locations = nil;
    if (t.borderConic) {
        _borderLayer.startPoint = CGPointMake(0.5, 0.5);
        _borderLayer.endPoint = CGPointMake(1.0, 0.5);
    } else {
        _borderLayer.startPoint = t.borderStart;
        _borderLayer.endPoint = t.borderEnd;
    }

    // 카드 안쪽 배경 (반투명 — 테두리 색이 은은하게 비친다)
    _innerBgLayer.type = t.innerRadial ? VNGradRadial() : VNGradAxial();
    _innerBgLayer.colors = VNCGColors(t.innerColors);
    _innerBgLayer.locations = t.innerLocs;
    _innerBgLayer.startPoint = t.innerStart;
    _innerBgLayer.endPoint = t.innerEnd;

    // 카드 뒤 앰비언트 글로우
    _ambientLayer.colors = @[(__bridge id)t.glow.CGColor,
                             (__bridge id)[t.glow colorWithAlphaComponent:0.26].CGColor,
                             (__bridge id)[UIColor clearColor].CGColor];

    // 제목 글로우 (Undo 1.2.2 — 헤더 제목 라벨 제거: U 배지 색으로 대신한다)

    // 스위치 색
    for (VNGlassSwitch *sw in _switches) {
        [sw setOnColorA:t.switchA colorB:t.switchB glow:t.glow];
    }

    // holo 3D 기울이기 / 글레어
    BOOL holo = [t.key isEqualToString:@"holo"];
    _holoHost.hidden = !holo;
    _tiltPan.enabled = holo;
    if (!holo) {
        [_shellView.layer removeAnimationForKey:@"vntiltback"];
        [VNTxn() begin];
        [VNTxn() setDisableActions:YES];
        _shellView.layer.transform = VN3DIdentity();
        [VNTxn() commit];
        _glareX = 0.5;
        _glareY = 0.4;
    }
}

- (void)applyViewTheme:(VNTheme *)t {
    _brandLabel.textColor = t.accent;
    _brandDot.layer.borderColor = [t.accent colorWithAlphaComponent:0.5].CGColor;
    _brandDot.backgroundColor = [t.accent colorWithAlphaComponent:0.12];
    [_headSwatch setColors:t.swatch conic:t.swatchConic];
    _sheenLayer.opacity = (t.fx == VNFxScan) ? 0.5 : 1.0;
    for (VNSettingRowView *row in _rows) {
        row.backgroundColor = t.rowBg;
        row.layer.borderColor = t.rowBorder.CGColor;
    }
    for (VNThemeCell *cell in _drawerCells) {
        [cell setActive:(cell.tag == _themeIndex)];
    }
    [_cycleNameBtn setTitle:t.shortName forState:UIControlStateNormal];
    UIFont *f = [UIFont systemFontOfSize:11.0 weight:UIFontWeightBold];
    CGSize ts = [t.shortName sizeWithAttributes:@{NSFontAttributeName: f}];
    _cycleNameWidth.constant = ceil(ts.width) + 10.0;
}

- (void)restartBorderAnimationsForTheme:(VNTheme *)t {
    [_borderLayer removeAnimationForKey:@"vnspin"];
    [_borderLayer removeAnimationForKey:@"vnpulse"];
    _borderLayer.opacity = 1.0;
    if (t.spin > 0.0) {
        CABasicAnimation *sp = VNNewBasicAnimation(@"transform.rotation.z");
        sp.fromValue = @(0.0);
        sp.toValue = @((CGFloat)M_PI * 2.0);
        sp.duration = t.spin;
        sp.repeatCount = HUGE_VALF;
        sp.timingFunction = VNCurveLinear();
        [_borderLayer addAnimation:sp forKey:@"vnspin"];
    }
    if (t.borderPulse) {
        CABasicAnimation *pu = VNNewBasicAnimation(@"opacity");
        pu.fromValue = @(0.72);
        pu.toValue = @(1.0);
        pu.duration = 1.2;
        pu.autoreverses = YES;
        pu.repeatCount = HUGE_VALF;
        pu.timingFunction = VNCurveEaseInOut();
        [_borderLayer addAnimation:pu forKey:@"vnpulse"];
    }
}

- (void)playThemePopForTheme:(VNTheme *)t {
    if (!_shellView) return;
    CATransform3D ident = VN3DIdentity();
    CAKeyframeAnimation *kf = VNNewKeyframeAnimation(@"transform");
    if (t.flipIn) {
        CATransform3D f1 = VN3DIdentity();
        f1 = VN3DRotate(f1, -6.0 * (CGFloat)M_PI / 180.0, 1.0, 0.0, 0.0);
        f1 = VN3DRotate(f1, 5.0 * (CGFloat)M_PI / 180.0, 0.0, 1.0, 0.0);
        f1 = VN3DScale(f1, 0.965, 0.965, 1.0);
        kf.values = @[[NSValue valueWithCATransform3D:f1], [NSValue valueWithCATransform3D:ident]];
        kf.keyTimes = @[@0.0, @1.0];
        kf.duration = 0.42;
        kf.timingFunction = VNNewTimingCurve(0.2f, 0.9f, 0.28f, 1.0f);
    } else {
        CATransform3D j1 = VN3DScale(ident, 1.045, 0.945, 1.0);
        CATransform3D j2 = VN3DScale(ident, 0.98, 1.03, 1.0);
        kf.values = @[[NSValue valueWithCATransform3D:j1], [NSValue valueWithCATransform3D:j2], [NSValue valueWithCATransform3D:ident]];
        kf.keyTimes = @[@0.0, @0.55, @1.0];
        kf.duration = 0.5;
        kf.timingFunction = VNCurveEaseOut();
    }
    [_shellView.layer removeAnimationForKey:@"vnpop"];
    [_shellView.layer addAnimation:kf forKey:@"vnpop"];
}

#pragma mark - 3-c-2) 레이어 레이아웃 · 테마별 연출

- (void)layoutStaticLayers {
    CGRect ib = _innerView.bounds;
    if (ib.size.width < 1.0 || ib.size.height < 1.0) return;
    [VNTxn() begin];
    [VNTxn() setDisableActions:YES];
    _innerBgLayer.frame = ib;
    _ambientLayer.frame = _ambientHost.bounds;
    [VNTxn() commit];
}

- (void)layoutBorderLayer {
    CGRect sb = _shellView.bounds;
    if (sb.size.width < 1.0 || sb.size.height < 1.0) return;
    VNTheme *t = [self currentTheme];
    [VNTxn() begin];
    [VNTxn() setDisableActions:YES];
    if (t.borderConic) {
        CGFloat diag = sqrt(sb.size.width * sb.size.width + sb.size.height * sb.size.height) + 12.0;
        _borderLayer.bounds = CGRectMake(0.0, 0.0, diag, diag);
    } else {
        _borderLayer.bounds = CGRectMake(0.0, 0.0, sb.size.width, sb.size.height);
    }
    _borderLayer.position = CGPointMake(sb.size.width / 2.0, sb.size.height / 2.0);
    [VNTxn() commit];
}

- (void)rebuildFxForTheme:(VNTheme *)t {
    NSArray *old = [_fxHost.layer.sublayers copy];
    for (CALayer *l in old) [l removeFromSuperlayer];
    _starLayers = nil;
    _blobLayers = nil;
    _scanReplicator = nil;
    _scanLine = nil;
    _scanBand = nil;
    _chromeLayer = nil;

    switch (t.fx) {
        case VNFxStars: {
            _starLayers = [NSMutableArray arrayWithCapacity:9];
            NSArray *cols = @[VNHexColor(0xffffff, 1.0), VNHexColor(0xc7d2fe, 1.0), VNHexColor(0xffffff, 1.0),
                              VNHexColor(0xbae6fd, 1.0), VNHexColor(0xffffff, 1.0), VNHexColor(0xddd6fe, 1.0),
                              VNHexColor(0xffffff, 1.0), VNHexColor(0x93c5fd, 1.0), VNHexColor(0xffffff, 1.0)];
            for (NSInteger i = 0; i < 9; i++) {
                CALayer *d = VNNewLayer();
                d.backgroundColor = ((UIColor *)cols[i]).CGColor;
                d.opacity = 0.7;
                [_fxHost.layer addSublayer:d];
                [_starLayers addObject:d];
            }
            break;
        }
        case VNFxScan: {
            _scanReplicator = VNNewReplicatorLayer();
            _scanLine = VNNewLayer();
            _scanLine.backgroundColor = VNHexColor(0x22c55e, 0.07).CGColor;
            [_scanReplicator addSublayer:_scanLine];
            [_fxHost.layer addSublayer:_scanReplicator];
            _scanBand = VNNewGradientLayer();
            _scanBand.type = VNGradAxial();
            _scanBand.colors = @[(__bridge id)[UIColor clearColor].CGColor,
                                 (__bridge id)VNHexColor(0x4ade80, 0.14).CGColor,
                                 (__bridge id)[UIColor clearColor].CGColor];
            _scanBand.locations = @[@0.0, @0.5, @1.0];
            _scanBand.startPoint = CGPointMake(0.5, 0.0);
            _scanBand.endPoint = CGPointMake(0.5, 1.0);
            [_fxHost.layer addSublayer:_scanBand];
            break;
        }
        case VNFxOcean: {
            _blobLayers = [NSMutableArray arrayWithCapacity:2];
            NSArray *cols = @[VNHexColor(0x2dd4bf, 0.28), VNHexColor(0x38bdf8, 0.24)];
            for (NSInteger i = 0; i < 2; i++) {
                CAGradientLayer *g = VNNewGradientLayer();
                g.type = VNGradRadial();
                g.startPoint = CGPointMake(0.5, 0.5);
                g.endPoint = CGPointMake(1.0, 1.0);
                g.colors = @[(__bridge id)((UIColor *)cols[i]).CGColor,
                             (__bridge id)[UIColor clearColor].CGColor];
                g.locations = @[@0.0, @1.0];
                [_fxHost.layer addSublayer:g];
                [_blobLayers addObject:g];
            }
            break;
        }
        case VNFxSunset: {
            _blobLayers = [NSMutableArray arrayWithCapacity:2];
            NSArray *cols = @[VNHexColor(0xfb923c, 0.28), VNHexColor(0xa855f7, 0.28)];
            for (NSInteger i = 0; i < 2; i++) {
                CAGradientLayer *g = VNNewGradientLayer();
                g.type = VNGradRadial();
                g.startPoint = CGPointMake(0.5, 0.5);
                g.endPoint = CGPointMake(1.0, 1.0);
                g.colors = @[(__bridge id)((UIColor *)cols[i]).CGColor,
                             (__bridge id)[UIColor clearColor].CGColor];
                g.locations = @[@0.0, @1.0];
                [_fxHost.layer addSublayer:g];
                [_blobLayers addObject:g];
            }
            break;
        }
        case VNFxChrome: {
            _chromeLayer = VNNewGradientLayer();
            _chromeLayer.type = VNGradAxial();
            _chromeLayer.startPoint = CGPointMake(0.0, 0.0);
            _chromeLayer.endPoint = CGPointMake(1.0, 1.0);
            _chromeLayer.colors = @[(__bridge id)[UIColor colorWithWhite:1.0 alpha:0.16].CGColor,
                                    (__bridge id)[UIColor clearColor].CGColor,
                                    (__bridge id)VNHexColor(0xcbd5e1, 0.14).CGColor,
                                    (__bridge id)[UIColor clearColor].CGColor,
                                    (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.12].CGColor];
            _chromeLayer.locations = @[@0.0, @0.32, @0.55, @0.78, @1.0];
            [_fxHost.layer addSublayer:_chromeLayer];
            break;
        }
        default:
            break;
    }
}

- (void)layoutFxLayers {
    CGRect b = _fxHost.bounds;
    CGFloat w = b.size.width, h = b.size.height;
    if (w < 10.0 || h < 10.0) return;
    _lastFxSize = b.size;
    VNTheme *t = [self currentTheme];

    [VNTxn() begin];
    [VNTxn() setDisableActions:YES];
    switch (t.fx) {
        case VNFxStars: {
            static const CGFloat px[9] = {0.14, 0.28, 0.42, 0.66, 0.84, 0.78, 0.54, 0.18, 0.90};
            static const CGFloat py[9] = {0.22, 0.68, 0.14, 0.28, 0.18, 0.76, 0.84, 0.82, 0.52};
            static const CGFloat pr[9] = {1.6, 1.2, 2.0, 1.2, 1.8, 1.4, 1.2, 1.6, 1.2};
            for (NSInteger i = 0; i < (NSInteger)_starLayers.count && i < 9; i++) {
                CALayer *d = (CALayer *)_starLayers[(NSUInteger)i];
                d.bounds = CGRectMake(0.0, 0.0, pr[i] * 2.0, pr[i] * 2.0);
                d.cornerRadius = pr[i];
                d.position = CGPointMake(w * px[i], h * py[i]);
            }
            break;
        }
        case VNFxScan: {
            _scanReplicator.frame = b;
            _scanLine.frame = CGRectMake(0.0, 0.0, w, 1.0);
            _scanReplicator.instanceTransform = VN3DTranslation(0.0, 4.0, 0.0);
            _scanReplicator.instanceCount = (NSInteger)ceil(h / 4.0) + 1;
            _scanBand.bounds = CGRectMake(0.0, 0.0, w, h * 0.42);
            _scanBand.position = CGPointMake(w / 2.0, -h * 0.21);
            break;
        }
        case VNFxOcean: {
            if (_blobLayers.count >= 2) {
                CAGradientLayer *a = (CAGradientLayer *)_blobLayers[0];
                CAGradientLayer *bb = (CAGradientLayer *)_blobLayers[1];
                a.bounds = CGRectMake(0.0, 0.0, w * 0.90, h * 0.55);
                a.position = CGPointMake(w * 0.30, h * 0.295);
                bb.bounds = CGRectMake(0.0, 0.0, w * 0.80, h * 0.50);
                bb.position = CGPointMake(w * 0.75, h * 0.70);
            }
            break;
        }
        case VNFxSunset: {
            if (_blobLayers.count >= 2) {
                CAGradientLayer *a = (CAGradientLayer *)_blobLayers[0];
                CAGradientLayer *bb = (CAGradientLayer *)_blobLayers[1];
                a.bounds = CGRectMake(0.0, 0.0, w * 0.95, h * 0.55);
                a.position = CGPointMake(w * 0.355, h * 0.225);
                bb.bounds = CGRectMake(0.0, 0.0, w * 0.80, h * 0.50);
                bb.position = CGPointMake(w * 0.75, h * 0.75);
            }
            break;
        }
        case VNFxChrome: {
            _chromeLayer.bounds = CGRectMake(0.0, 0.0, w * 2.2, h * 1.6);
            _chromeLayer.position = CGPointMake(w / 2.0, h / 2.0);
            break;
        }
        default:
            break;
    }
    [VNTxn() commit];

    [self startFxAnimationsForTheme:t];
}

- (void)startFxAnimationsForTheme:(VNTheme *)t {
    CGRect b = _fxHost.bounds;
    CGFloat w = b.size.width, h = b.size.height;
    CAMediaTimingFunction *ease = VNCurveEaseInOut();
    CAMediaTimingFunction *lin = VNCurveLinear();

    switch (t.fx) {
        case VNFxStars: {
            for (NSInteger i = 0; i < (NSInteger)_starLayers.count; i++) {
                CALayer *d = (CALayer *)_starLayers[(NSUInteger)i];
                [d removeAnimationForKey:@"vntwinkle"];
                CABasicAnimation *tw = VNNewBasicAnimation(@"opacity");
                tw.fromValue = @(0.45);
                tw.toValue = @(0.95);
                tw.duration = 2.8;
                tw.autoreverses = YES;
                tw.repeatCount = HUGE_VALF;
                tw.timingFunction = ease;
                tw.timeOffset = (CGFloat)(i % 5) * 0.37;
                [d addAnimation:tw forKey:@"vntwinkle"];
            }
            break;
        }
        case VNFxScan: {
            [_scanBand removeAnimationForKey:@"vnscan"];
            CABasicAnimation *ba = VNNewBasicAnimation(@"position.y");
            ba.fromValue = @(-h * 0.21);
            ba.toValue = @(h * 1.21);
            ba.duration = 3.6;
            ba.repeatCount = HUGE_VALF;
            ba.timingFunction = lin;
            [_scanBand addAnimation:ba forKey:@"vnscan"];
            break;
        }
        case VNFxOcean:
        case VNFxSunset: {
            CGFloat dur = (t.fx == VNFxOcean) ? 7.0 : 8.0;
            CGFloat dx = w * (t.fx == VNFxOcean ? 0.08 : 0.07);
            CGFloat dy = h * (t.fx == VNFxOcean ? 0.06 : 0.05);
            for (NSInteger i = 0; i < (NSInteger)_blobLayers.count; i++) {
                CAGradientLayer *g = (CAGradientLayer *)_blobLayers[(NSUInteger)i];
                [g removeAnimationForKey:@"vndrift"];
                CGPoint p1 = CGPointMake(i == 0 ? -dx : dx, i == 0 ? -dy : dy);
                CGPoint p2 = CGPointMake(i == 0 ? dx : -dx, i == 0 ? dy : -dy);
                CAKeyframeAnimation *dr = VNNewKeyframeAnimation(@"transform.translation");
                dr.values = @[[NSValue valueWithCGPoint:p1], [NSValue valueWithCGPoint:p2], [NSValue valueWithCGPoint:p1]];
                dr.keyTimes = @[@0.0, @0.5, @1.0];
                dr.duration = dur;
                dr.repeatCount = HUGE_VALF;
                dr.timingFunction = ease;
                [g addAnimation:dr forKey:@"vndrift"];
            }
            break;
        }
        case VNFxChrome: {
            [_chromeLayer removeAnimationForKey:@"vnchrome"];
            CGFloat bw = w * 2.2;
            CABasicAnimation *sl = VNNewBasicAnimation(@"position.x");
            sl.fromValue = @(w / 2.0 - bw * 0.22);
            sl.toValue = @(w / 2.0 + bw * 0.22);
            sl.duration = 5.0;
            sl.autoreverses = YES;
            sl.repeatCount = HUGE_VALF;
            sl.timingFunction = ease;
            [_chromeLayer addAnimation:sl forKey:@"vnchrome"];
            break;
        }
        default:
            break;
    }
}

- (void)layoutSheenLayer {
    CGRect b = _sheenHost.bounds;
    CGFloat w = b.size.width, h = b.size.height;
    if (w < 10.0 || h < 10.0) return;
    CGFloat bw = w * 0.48, bh = h * 1.25;

    [VNTxn() begin];
    [VNTxn() setDisableActions:YES];
    _sheenLayer.bounds = CGRectMake(0.0, 0.0, bw, bh);
    _sheenLayer.position = CGPointMake(-bw, h / 2.0);
    CATransform3D sk = VN3DIdentity();
    sk.m12 = -0.404;
    _sheenLayer.transform = sk;
    [VNTxn() commit];

    [_sheenLayer removeAnimationForKey:@"vnsheen"];
    CAKeyframeAnimation *a = VNNewKeyframeAnimation(@"position.x");
    a.values = @[@(-bw * 0.5), @(w * 0.22), @(w + bw * 0.5), @(w + bw * 0.5)];
    a.keyTimes = @[@0.0, @0.18, @0.55, @1.0];
    a.duration = 4.2;
    a.repeatCount = HUGE_VALF;
    CAMediaTimingFunction *e = VNCurveEaseInOut();
    CAMediaTimingFunction *l = VNCurveLinear();
    a.timingFunctions = @[e, e, l];
    [_sheenLayer addAnimation:a forKey:@"vnsheen"];
}

- (void)layoutHoloGlareLayer {
    CGRect b = _holoHost.bounds;
    if (b.size.width < 10.0 || b.size.height < 10.0) return;
    [VNTxn() begin];
    [VNTxn() setDisableActions:YES];
    _holoGlareLayer.bounds = b;
    _holoGlareLayer.position = CGPointMake(b.size.width / 2.0, b.size.height / 2.0);
    [VNTxn() commit];
    [self updateHoloGlareAtX:_glareX y:_glareY];
}

- (void)updateHoloGlareAtX:(CGFloat)x y:(CGFloat)y {
    CGFloat gx = (x < 0.0) ? 0.0 : (x > 1.0 ? 1.0 : x);
    CGFloat gy = (y < 0.0) ? 0.0 : (y > 1.0 ? 1.0 : y);
    [VNTxn() begin];
    [VNTxn() setDisableActions:YES];
    _holoGlareLayer.startPoint = CGPointMake(gx, gy);
    _holoGlareLayer.endPoint = CGPointMake(gx + 0.42, gy + 0.36);
    [VNTxn() commit];
}

#pragma mark - 3-c-3) 파티클 버스트 (스파크 · 워프 · 물방울 · 매트릭스 글리프)

static CGFloat VNSpawnSparks(CALayer *host, NSArray *colors, CGPoint center, CGFloat cardW, CGFloat cardH) {
    NSUInteger nc = colors.count;
    CAMediaTimingFunction *easeOut = VNCurveEaseOut();
    CAMediaTimingFunction *easeIn = VNCurveEaseIn();
    CGFloat maxLife = 0.0;
    for (NSInteger i = 0; i < 36; i++) {
        UIColor *col = (UIColor *)colors[(NSUInteger)i % nc];
        CGFloat ang = ((CGFloat)(2.0 * M_PI * i) / 36.0) + (VNRand01() - 0.5) * 0.25;
        CGFloat spd = 90.0 + VNRand01() * 200.0;
        CGFloat vx = cos(ang) * spd;
        CGFloat vy = sin(ang) * spd - 26.0;
        CGFloat life = 0.72 + VNRand01() * 0.38;
        if (life > maxLife) maxLife = life;
        CGFloat r = 1.5 + VNRand01() * 2.6;
        CGPoint p0 = CGPointMake(center.x + (VNRand01() - 0.5) * cardW * 0.5,
                                 center.y + (VNRand01() - 0.5) * cardH * 0.4);
        CGPoint p1 = CGPointMake(p0.x + vx * life * 0.45, p0.y + vy * life * 0.45 + 10.0);
        CGPoint p2 = CGPointMake(p0.x + vx * life * 0.80, p0.y + vy * life * 0.80 + 34.0);

        CALayer *d = VNNewLayer();
        d.bounds = CGRectMake(0.0, 0.0, r * 2.0, r * 2.0);
        d.cornerRadius = r;
        d.backgroundColor = col.CGColor;
        d.position = p0;
        d.opacity = 0.0;
        [host addSublayer:d];

        CAKeyframeAnimation *pa = VNNewKeyframeAnimation(@"position");
        pa.values = @[[NSValue valueWithCGPoint:p0], [NSValue valueWithCGPoint:p1], [NSValue valueWithCGPoint:p2]];
        pa.keyTimes = @[@0.0, @0.45, @1.0];
        pa.duration = life;
        pa.timingFunction = easeOut;

        CABasicAnimation *oa = VNNewBasicAnimation(@"opacity");
        oa.fromValue = @(1.0);
        oa.toValue = @(0.0);
        oa.duration = life;
        oa.timingFunction = easeIn;

        CABasicAnimation *sa = VNNewBasicAnimation(@"transform.scale");
        sa.fromValue = @(1.0);
        sa.toValue = @(0.45);
        sa.duration = life;

        CAAnimationGroup *g = VNNewAnimationGroup();
        g.animations = @[pa, oa, sa];
        g.duration = life;
        [d addAnimation:g forKey:@"vnburst"];
    }
    return maxLife;
}

static CGFloat VNSpawnWarp(CALayer *host, NSArray *colors, CGPoint center, CGFloat cardW, CGFloat cardH) {
    NSUInteger nc = colors.count;
    CAMediaTimingFunction *easeOut = VNCurveEaseOut();
    CGFloat maxLife = 0.0;
    for (NSInteger i = 0; i < 42; i++) {
        UIColor *col = (UIColor *)colors[(NSUInteger)i % nc];
        CGFloat ang = VNRand01() * (CGFloat)(2.0 * M_PI);
        CGFloat dist = 14.0 + VNRand01() * 56.0;
        CGFloat spd = 150.0 + VNRand01() * 260.0;
        CGFloat life = 0.55 + VNRand01() * 0.30;
        if (life > maxLife) maxLife = life;
        CGFloat len = 14.0 + VNRand01() * 24.0;
        CGFloat thick = 1.4 + VNRand01() * 2.0;
        CGPoint p0 = CGPointMake(center.x + cos(ang) * dist, center.y + sin(ang) * dist);
        CGFloat travel = spd * life;
        CGPoint p1 = CGPointMake(p0.x + cos(ang) * travel, p0.y + sin(ang) * travel);

        CALayer *s = VNNewLayer();
        s.bounds = CGRectMake(0.0, 0.0, len, thick);
        s.cornerRadius = thick / 2.0;
        s.backgroundColor = col.CGColor;
        s.position = p0;
        s.opacity = 0.0;
        s.transform = VN3DRotate(VN3DIdentity(), ang, 0.0, 0.0, 1.0);
        [host addSublayer:s];

        CABasicAnimation *pa = VNNewBasicAnimation(@"position");
        pa.fromValue = [NSValue valueWithCGPoint:p0];
        pa.toValue = [NSValue valueWithCGPoint:p1];
        pa.duration = life;
        pa.timingFunction = easeOut;

        CABasicAnimation *oa = VNNewBasicAnimation(@"opacity");
        oa.fromValue = @(1.0);
        oa.toValue = @(0.0);
        oa.duration = life;
        oa.timingFunction = easeOut;

        CABasicAnimation *wa = VNNewBasicAnimation(@"bounds.size.width");
        wa.fromValue = @(len);
        wa.toValue = @(len * 2.0);
        wa.duration = life;
        wa.timingFunction = easeOut;

        CAAnimationGroup *g = VNNewAnimationGroup();
        g.animations = @[pa, oa, wa];
        g.duration = life;
        [s addAnimation:g forKey:@"vnburst"];
    }
    return maxLife;
}

static CGFloat VNSpawnBubbles(CALayer *host, NSArray *colors, CGPoint center, CGFloat cardW, CGFloat cardH) {
    NSUInteger nc = colors.count;
    CAMediaTimingFunction *easeOut = VNCurveEaseOut();
    CAMediaTimingFunction *lin = VNCurveLinear();
    CGFloat maxLife = 0.0;
    for (NSInteger i = 0; i < 28; i++) {
        UIColor *col = (UIColor *)colors[(NSUInteger)i % nc];
        CGFloat r = 3.0 + VNRand01() * 5.0;
        CGFloat x = center.x + (VNRand01() - 0.5) * cardW * 0.9;
        CGFloat y = center.y + cardH * 0.5 - VNRand01() * cardH * 0.45;
        CGFloat rise = 34.0 + VNRand01() * 64.0;
        CGFloat drift = (VNRand01() - 0.5) * 22.0;
        CGFloat life = 1.05 + VNRand01() * 0.45;
        if (life > maxLife) maxLife = life;
        CGPoint p0 = CGPointMake(x, y);
        CGPoint pm = CGPointMake(x + drift * 0.5, y - rise * 0.5);
        CGPoint p2 = CGPointMake(x + drift, y - rise);

        CALayer *b = VNNewLayer();
        b.bounds = CGRectMake(0.0, 0.0, r * 2.0, r * 2.0);
        b.cornerRadius = r;
        b.backgroundColor = [UIColor clearColor].CGColor;
        b.borderWidth = 1.6;
        b.borderColor = col.CGColor;
        b.position = p0;
        b.opacity = 0.0;
        [host addSublayer:b];

        CAKeyframeAnimation *pa = VNNewKeyframeAnimation(@"position");
        pa.values = @[[NSValue valueWithCGPoint:p0], [NSValue valueWithCGPoint:pm], [NSValue valueWithCGPoint:p2]];
        pa.keyTimes = @[@0.0, @0.5, @1.0];
        pa.duration = life;
        pa.timingFunction = easeOut;

        CABasicAnimation *oa = VNNewBasicAnimation(@"opacity");
        oa.fromValue = @(0.9);
        oa.toValue = @(0.0);
        oa.duration = life;
        oa.timingFunction = lin;

        CABasicAnimation *sa = VNNewBasicAnimation(@"transform.scale");
        sa.fromValue = @(0.8);
        sa.toValue = @(1.18);
        sa.duration = life;

        CAAnimationGroup *g = VNNewAnimationGroup();
        g.animations = @[pa, oa, sa];
        g.duration = life;
        [b addAnimation:g forKey:@"vnburst"];
    }
    return maxLife;
}

static CGFloat VNSpawnMatrixGlyphs(CALayer *host, NSArray *colors, CGPoint center, CGFloat cardW, CGFloat cardH) {
    static const char *glyphs = "01UNDO$#";
    NSUInteger gl = strlen(glyphs);
    NSUInteger nc = colors.count;
    CGFloat scale = [UIScreen mainScreen].scale;
    CAMediaTimingFunction *lin = VNCurveLinear();
    CGFloat maxLife = 0.0;
    for (NSInteger i = 0; i < 26; i++) {
        UIColor *col = (UIColor *)colors[(NSUInteger)i % nc];
        CGFloat fs = 11.0 + VNRand01() * 5.0;
        CGFloat x = center.x + (VNRand01() - 0.5) * cardW * 0.86;
        CGFloat y = center.y - cardH * 0.5 + 6.0 + VNRand01() * cardH * 0.62;
        CGFloat life = 1.05 + VNRand01() * 0.45;
        if (life > maxLife) maxLife = life;
        CGFloat fall = 46.0 + VNRand01() * 66.0;
        char ch[2];
        ch[0] = glyphs[arc4random_uniform((uint32_t)gl)];
        ch[1] = 0;

        CATextLayer *tl = VNNewTextLayer();
        tl.contentsScale = scale;
        tl.string = [NSString stringWithUTF8String:ch];
        tl.font = (__bridge CFTypeRef)@"Menlo-Bold";
        tl.fontSize = fs;
        tl.foregroundColor = col.CGColor;
        tl.alignmentMode = VNTextAlignCenter();
        tl.bounds = CGRectMake(0.0, 0.0, 18.0, 20.0);
        tl.position = CGPointMake(x, y);
        tl.opacity = 0.0;
        [host addSublayer:tl];

        CABasicAnimation *pa = VNNewBasicAnimation(@"position.y");
        pa.fromValue = @(y);
        pa.toValue = @(y + fall);
        pa.duration = life;
        pa.timingFunction = lin;

        CABasicAnimation *oa = VNNewBasicAnimation(@"opacity");
        oa.fromValue = @(1.0);
        oa.toValue = @(0.0);
        oa.duration = life;
        oa.timingFunction = lin;

        CAAnimationGroup *g = VNNewAnimationGroup();
        g.animations = @[pa, oa];
        g.duration = life;
        [tl addAnimation:g forKey:@"vnburst"];
    }
    return maxLife;
}

- (void)spawnBurstForTheme:(VNTheme *)t {
    if (!_burstHost || t.burst == VNBurstNone || t.burstColors.count == 0) return;

    // (Undo 1.2.3) 레이아웃 전(폭 0)이어도 조용히 포기하지 않는다 — _innerView → cardShadowView → 화면 중앙 순으로 대체.
    CGRect cardRect = CGRectMake(0.0, 0.0, 0.0, 0.0);   // CGRectZero 는 CoreGraphics 외부 심볼(미연결) → CGRectMake
    if (_innerView.bounds.size.width >= 10.0 && _innerView.bounds.size.height >= 10.0) {
        cardRect = [self.view convertRect:_innerView.bounds fromView:_innerView];
    } else if (self.cardShadowView.bounds.size.width >= 10.0 && self.cardShadowView.bounds.size.height >= 10.0) {
        cardRect = [self.view convertRect:self.cardShadowView.bounds fromView:self.cardShadowView];
    }
    if (cardRect.size.width < 10.0 || cardRect.size.height < 10.0) {
        CGFloat fw = self.view.bounds.size.width, fh = self.view.bounds.size.height;
        CGFloat w = MIN(fw - 32.0, 350.0), h = MIN(fh - 100.0, 660.0);
        if (w < 10.0) { w = 350.0; fw = 382.0; }
        if (h < 10.0) { h = 660.0; fh = 852.0; }
        cardRect = CGRectMake((fw - w) / 2.0, (fh - h) / 2.0, w, h);
    }
    CGFloat cw = cardRect.size.width, ch = cardRect.size.height;
    CGPoint center = CGPointMake(cardRect.origin.x + cw / 2.0, cardRect.origin.y + ch / 2.0);

    _burstToken += 1;
    NSInteger token = _burstToken;
    NSArray *old = [_burstHost.layer.sublayers copy];
    for (CALayer *l in old) [l removeFromSuperlayer];

    // (Undo 1.2.3) 파티클 정리는 dispatch_after 로. 1.2.2 는 이 자리에 [VNTxn() setCompletionBlock:^{ removeFromSuperlayer }] 를
    //   disableActions 트랜잭션 안에 넣었는데, 그 블록이 커밋 직후(0.00초) 실행되어 42 워프 / 36 스파크 / 28 물방울 / 26 글리프
    //   레이어를 애니메이션이 보이기도 전에 전부 제거했다(실기기 "버스트 안 터지고 ㅠㅠ").
    //   이제 각 스포너가 실제 최대 수명(maxLife)을 돌려주고, maxLife + 0.15초 뒤 토큰이 그대로일 때만 정리한다.
    CGFloat maxLife = 0.0;
    [VNTxn() begin];
    [VNTxn() setDisableActions:YES];
    switch (t.burst) {
        case VNBurstSpark:
        case VNBurstDust:
            maxLife = VNSpawnSparks(_burstHost.layer, t.burstColors, center, cw, ch);
            break;
        case VNBurstWarp:
            maxLife = VNSpawnWarp(_burstHost.layer, t.burstColors, center, cw, ch);
            break;
        case VNBurstBubble:
            maxLife = VNSpawnBubbles(_burstHost.layer, t.burstColors, center, cw, ch);
            break;
        case VNBurstMatrix:
            maxLife = VNSpawnMatrixGlyphs(_burstHost.layer, t.burstColors, center, cw, ch);
            break;
        default:
            break;
    }
    [VNTxn() commit];

    if (maxLife <= 0.0) return;
    __weak typeof(self) ws = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((maxLife + 0.15) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(ws) s = ws;
        if (!s) return;
        if (token != s->_burstToken) return;
        NSArray *subs = [s->_burstHost.layer.sublayers copy];
        for (CALayer *l in subs) [l removeFromSuperlayer];
    });
}

#pragma mark - 3-c-4) 설정 행 만들기 · 토글 핸들러

- (UIView *)wrappedLabelText:(NSString *)text font:(UIFont *)font color:(UIColor *)color insets:(UIEdgeInsets)insets {
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(0.0, 0.0, 0.0, 0.0)];
    l.translatesAutoresizingMaskIntoConstraints = NO;
    l.text = text;
    l.font = font;
    l.textColor = color;
    l.numberOfLines = 0;
    UIStackView *w = [[UIStackView alloc] initWithArrangedSubviews:@[l]];
    w.layoutMarginsRelativeArrangement = YES;
    w.layoutMargins = insets;
    return w;
}

- (UIView *)sectionHeader:(NSString *)text {
    return [self wrappedLabelText:text
                             font:[UIFont systemFontOfSize:11.5 weight:UIFontWeightBold]
                            color:[UIColor colorWithWhite:1.0 alpha:0.58]
                           insets:UIEdgeInsetsMake(4.0, 4.0, 0.0, 4.0)];
}

- (UIView *)sectionFooter:(NSString *)text {
    return [self wrappedLabelText:text
                             font:[UIFont systemFontOfSize:10.5 weight:UIFontWeightRegular]
                            color:[UIColor colorWithWhite:1.0 alpha:0.45]
                           insets:UIEdgeInsetsMake(0.0, 4.0, 2.0, 4.0)];
}

- (void)addSwitchRowTitle:(NSString *)title detail:(NSString *)detail on:(BOOL)on tag:(NSInteger)tag action:(SEL)action {
    VNSettingRowView *row = [[VNSettingRowView alloc] initWithTitle:title detail:detail hasSwitch:YES];
    row.sw.tag = tag;
    [row.sw setOn:on animated:NO];
    [row.sw addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    [_switches addObject:row.sw];
    [_rows addObject:row];
    [_stack addArrangedSubview:row];
}

- (void)addInfoRowTitle:(NSString *)title detail:(NSString *)detail {
    VNSettingRowView *row = [[VNSettingRowView alloc] initWithTitle:title detail:detail hasSwitch:NO];
    [_rows addObject:row];
    [_stack addArrangedSubview:row];
}

- (void)adsChanged:(VNGlassSwitch *)sw {
    VNSetBool(kKeyAdsHidden, sw.isOn);
    [self showRestartAlertWithTitle:@"광고 숨김"];
}

- (void)projectionChanged:(VNGlassSwitch *)sw {
    VNSetBool(kKeyProjection, sw.isOn);
    [self showRestartAlertWithTitle:@"삭제된 메시지 보기"];
}

- (void)badgeChanged:(VNGlassSwitch *)sw {
    VNSetBool(kKeyBadge, sw.isOn);
    [self showRestartAlertWithTitle:@"삭제된 메시지 [삭제됨] 표시"];
}

- (void)shakeChanged:(VNGlassSwitch *)sw { VNSetBool(kKeyShakeMenu, sw.isOn); }
- (void)hapticsChanged:(VNGlassSwitch *)sw { VNSetBool(kKeyHaptics, sw.isOn); }

- (void)showRestartAlertWithTitle:(NSString *)title {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:title
                                                               message:@"앱을 완전히 종료했다가 다시 켜면 적용됩니다."
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"확인" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

#pragma mark - 3-c-5) 스위처 동작 · 닫기 · holo 기울이기

- (void)headThemeTapped {
    [self toggleDrawer];
}

- (void)themeCellTapped:(VNThemeCell *)cell {
    [self applyThemeIndex:cell.tag animated:YES burst:YES haptic:YES];
}

- (void)cycleThemeBy:(NSInteger)dir {
    [self applyThemeIndex:_themeIndex + dir animated:YES burst:YES haptic:YES];
}

- (void)prevTapped { [self cycleThemeBy:-1]; }
- (void)nextTapped { [self cycleThemeBy:1]; }
- (void)nameTapped { [self cycleThemeBy:1]; }

- (void)toggleDrawer {
    _drawerOpen = !_drawerOpen;
    _drawerHeight.constant = _drawerOpen ? 120.0 : 0.0;
    [_headThemeBtn setOpenStyle:_drawerOpen];
    VNLightHaptic();
    __weak typeof(self) ws = self;
    [UIView animateWithDuration:0.28 delay:0.0 usingSpringWithDamping:0.9 initialSpringVelocity:0.4
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        __strong typeof(ws) s = ws;
        if (!s) return;
        s->_drawerHost.alpha = s->_drawerOpen ? 1.0 : 0.0;
        [s.view layoutIfNeeded];
    } completion:nil];
}

- (void)backdropTapped:(UITapGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateEnded) [self close];
}

- (void)closeTapped {
    [self close];
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)handleTiltPan:(UIPanGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateBegan || g.state == UIGestureRecognizerStateChanged) {
        CGPoint p = [g locationInView:_innerView];
        CGFloat w = _innerView.bounds.size.width;
        CGFloat h = _innerView.bounds.size.height;
        if (w < 1.0 || h < 1.0) return;
        CGFloat px = p.x / w;
        if (px < 0.0) px = 0.0;
        if (px > 1.0) px = 1.0;
        CGFloat py = p.y / h;
        if (py < 0.0) py = 0.0;
        if (py > 1.0) py = 1.0;
        CGFloat ry = (px - 0.5) * 18.0 * (CGFloat)M_PI / 180.0;
        CGFloat rx = (0.5 - py) * 14.0 * (CGFloat)M_PI / 180.0;
        CATransform3D tt = VN3DIdentity();
        tt.m34 = -1.0 / 1100.0;
        tt = VN3DRotate(tt, rx, 1.0, 0.0, 0.0);
        tt = VN3DRotate(tt, ry, 0.0, 1.0, 0.0);
        tt = VN3DScale(tt, 1.02, 1.02, 1.0);
        _glareX = px;
        _glareY = py;
        [VNTxn() begin];
        [VNTxn() setDisableActions:YES];
        _shellView.layer.transform = tt;
        [VNTxn() commit];
        [self updateHoloGlareAtX:px y:py];
    } else if (g.state == UIGestureRecognizerStateEnded ||
               g.state == UIGestureRecognizerStateCancelled ||
               g.state == UIGestureRecognizerStateFailed) {
        CALayer *pl = _shellView.layer.presentationLayer ? (CALayer *)_shellView.layer.presentationLayer : _shellView.layer;
        CATransform3D from = pl.transform;
        _shellView.layer.transform = VN3DIdentity();
        CABasicAnimation *back = VNNewBasicAnimation(@"transform");
        back.fromValue = [NSValue valueWithCATransform3D:from];
        back.toValue = [NSValue valueWithCATransform3D:VN3DIdentity()];
        back.duration = 0.35;
        back.timingFunction = VNNewTimingCurve(0.22f, 1.0f, 0.36f, 1.0f);
        [_shellView.layer addAnimation:back forKey:@"vntiltback"];
        _glareX = 0.5;
        _glareY = 0.4;
        [self updateHoloGlareAtX:0.5 y:0.4];
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)touch {
    if (g != _tiltPan) return YES;
    if (![[self currentTheme].key isEqualToString:@"holo"]) return NO;
    UIView *v = touch.view;
    UIView *p = v;
    while (p && p != _innerView) {
        if ([p isKindOfClass:[UIControl class]]) return NO;
        p = p.superview;
    }
    if ([v isDescendantOfView:_scrollView]) return NO;
    return YES;
}

@end

#pragma mark - 3-b) 설정 카드 '리퀴드 젤리 팝' 전환

static char kVNSettingsTransitionKey;

// (v21) CoreGraphics 미연결 빌드 — CGAffineTransformIdentity/MakeScale 외부 심볼 대신 구조체를 직접 만든다.
static inline CGAffineTransform VNScaleTransform(CGFloat sx, CGFloat sy) {
    CGAffineTransform t;
    t.a = sx; t.b = 0.0; t.c = 0.0; t.d = sy; t.tx = 0.0; t.ty = 0.0;
    return t;
}
static inline CGAffineTransform VNIdentityTransform(void) {
    return VNScaleTransform(1.0, 1.0);
}

@interface VNJellyAnimator : NSObject <UIViewControllerAnimatedTransitioning>
@property (nonatomic, assign) BOOL presenting;
@end

@implementation VNJellyAnimator

- (NSTimeInterval)transitionDuration:(id<UIViewControllerContextTransitioning>)transitionContext {
    return self.presenting ? 0.60 : 0.22;
}

- (void)animateTransition:(id<UIViewControllerContextTransitioning>)transitionContext {
    UIView *container = transitionContext.containerView;
    if (!container) { [transitionContext completeTransition:YES]; return; }

    if (self.presenting) {
        UIViewController *toVC = [transitionContext viewControllerForKey:UITransitionContextToViewControllerKey];
        if (![toVC isKindOfClass:[VNSettingsViewController class]]) { [transitionContext completeTransition:YES]; return; }
        VNSettingsViewController *settings = (VNSettingsViewController *)toVC;
        UIView *toView = settings.view;
        [container addSubview:toView];
        toView.frame = container.bounds;
        toView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [toView layoutIfNeeded];

        UIView *card = settings.cardShadowView;
        UIView *blur = settings.blurView;
        blur.alpha = 0.0;
        card.alpha = 0.0;
        card.transform = VNIdentityTransform();
        card.layer.transform = VN3DIdentity();
        // (Undo 1.2.3) 3D 원근(m34) 폐기 — 무대·self.view 의 sublayerTransform 은 항상 identity.
        //   1.2.2 는 무대 layer.sublayerTransform.m34 = -1/1100 + cardShadowView.layer.zPosition = 500 조합으로
        //   카드를 1.83배(회전 z 오프셋까지 겹치면 ~2.4배)로 투영해 화면 밖으로 잘렸고(f_06~f_08), 완료 블록이
        //   sublayerTransform 을 identity 로 되돌리는 순간 1.0배로 뚝 스냅했다(f_09).
        //   이제 열림 팝은 cardShadowView.transform(CGAffineTransform) 만으로 만든다.
        settings.view.layer.sublayerTransform = VN3DIdentity();
        if (settings.cardStageView) settings.cardStageView.layer.sublayerTransform = VN3DIdentity();

        // (Undo 1.2.1) 첫 열림 파티클 버스트 — 카드가 튀어오르는 순간 볼 수 있게 전환 시작과 함께 예약한다.
        [settings triggerOpenBurstIfNeeded];

        // 배경 블러 0.22초 ease-out · 카드 0.14초 ease-out — 반투명 고스트 없이 선명하게 등장
        [UIView animateWithDuration:0.22 delay:0.0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction animations:^{
            blur.alpha = 1.0;
        } completion:nil];
        [UIView animateWithDuration:0.14 delay:0.0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction animations:^{
            card.alpha = 1.0;
        } completion:nil];

        // (Undo 1.2.3) 테마별 등장 팝 — 스케일+리프트(flip 계열) / 스쿼시&스트레치(jelly 계열)
        if ([settings wantsFlipEntrance]) {
            [self animateFlipInWithCard:card context:transitionContext];
        } else {
            [self animateJellyPopWithCard:card context:transitionContext];
        }
    } else {
        UIViewController *fromVC = [transitionContext viewControllerForKey:UITransitionContextFromViewControllerKey];
        UIView *fromView = fromVC.view;
        UIView *card = nil;
        UIView *blur = nil;
        UIView *stage = nil;
        VNSettingsViewController *settings = nil;
        if ([fromVC isKindOfClass:[VNSettingsViewController class]]) {
            settings = (VNSettingsViewController *)fromVC;
            card = settings.cardShadowView;
            blur = settings.blurView;
            stage = settings.cardStageView;
        }
        [UIView animateWithDuration:0.22 delay:0.0 options:UIViewAnimationOptionCurveEaseIn animations:^{
            card.transform = VNScaleTransform(0.90, 0.90);
            card.alpha = 0.0;
            blur.alpha = 0.0;
        } completion:^(BOOL finished) {
            card.transform = VNIdentityTransform();
            card.layer.transform = VN3DIdentity();
            if (stage) stage.layer.sublayerTransform = VN3DIdentity();
            if (settings) {
                [settings resetCardStageTransform];
            } else if (card.superview) {
                card.superview.layer.sublayerTransform = VN3DIdentity();
            }
            card.alpha = 1.0;
            blur.alpha = 1.0;
            [fromView removeFromSuperview];
            [transitionContext completeTransition:YES];
        }];
    }
}

// (Undo 1.2.3) 등장 팝 공통 헬퍼 — CoreGraphics 미연결 빌드라 CGAffineTransform 구조체를 직접 만든다.
static inline CGAffineTransform VNPopTransform(CGFloat sx, CGFloat sy, CGFloat ty) {
    CGAffineTransform t;
    t.a = sx; t.b = 0.0; t.c = 0.0; t.d = sy; t.tx = 0.0; t.ty = ty;
    return t;
}

// (Undo 1.2.3) flip 계열 테마(네온·홀로·크롬·매트릭스·스페이스) — 3D 회전 없이 스케일+리프트 팝 (0.48s)
//   0.80 / ty +28 → 55% 1.035 / ty -4 → identity. 알파 0→1(0.14s)은 presenting 블록에서 따로 건다.
- (void)animateFlipInWithCard:(UIView *)card context:(id<UIViewControllerContextTransitioning>)transitionContext {
    card.transform = VNPopTransform(0.80, 0.80, 28.0);
    [UIView animateKeyframesWithDuration:0.48 delay:0.0
                                 options:UIViewKeyframeAnimationOptionCalculationModeLinear | UIViewKeyframeAnimationOptionAllowUserInteraction
                              animations:^{
        [UIView addKeyframeWithRelativeStartTime:0.0 relativeDuration:0.55 animations:^{
            card.transform = VNPopTransform(1.035, 1.035, -4.0);
        }];
        [UIView addKeyframeWithRelativeStartTime:0.55 relativeDuration:0.45 animations:^{
            card.transform = VNIdentityTransform();
        }];
    } completion:^(BOOL finished) {
        // 최종 상태는 반드시 identity — 레티나(@3x)에서 글자·선이 흐려지지 않는다.
        card.transform = VNIdentityTransform();
        card.layer.transform = VN3DIdentity();
        card.alpha = 1.0;
        [card setNeedsLayout];
        [card layoutIfNeeded];
        [transitionContext completeTransition:YES];
    }];
}

// (Undo 1.2.3) 젤리 계열 테마(오로라·골드·젤리·오션·선셋) — 스쿼시&스트레치 젤리 팝 (0.56s)
//   0.72×1.18 / ty +30 → 40% 1.05×0.94 / ty -5 → 68% 0.98×1.02 / ty +2 → identity.
- (void)animateJellyPopWithCard:(UIView *)card context:(id<UIViewControllerContextTransitioning>)transitionContext {
    card.transform = VNPopTransform(0.72, 1.18, 30.0);
    [UIView animateKeyframesWithDuration:0.56 delay:0.0
                                 options:UIViewKeyframeAnimationOptionCalculationModeLinear | UIViewKeyframeAnimationOptionAllowUserInteraction
                              animations:^{
        [UIView addKeyframeWithRelativeStartTime:0.0 relativeDuration:0.40 animations:^{
            card.transform = VNPopTransform(1.05, 0.94, -5.0);
        }];
        [UIView addKeyframeWithRelativeStartTime:0.40 relativeDuration:0.28 animations:^{
            card.transform = VNPopTransform(0.98, 1.02, 2.0);
        }];
        [UIView addKeyframeWithRelativeStartTime:0.68 relativeDuration:0.32 animations:^{
            card.transform = VNIdentityTransform();
        }];
    } completion:^(BOOL finished) {
        card.transform = VNIdentityTransform();
        card.layer.transform = VN3DIdentity();
        card.alpha = 1.0;
        [card setNeedsLayout];
        [card layoutIfNeeded];
        [transitionContext completeTransition:YES];
    }];
}
@end

// (v21) 커스텀 모달의 프레젠테이션 컨트롤러 — 아래에 깔린 카카오톡 화면(블러 배경)을 그대로 두고,
//   설정 카드의 뷰를 컨테이너 전체 크기로 둔다.
@interface VNSettingsPresentationController : UIPresentationController
@end

@implementation VNSettingsPresentationController

- (BOOL)shouldRemovePresentersView { return NO; }

- (CGRect)frameOfPresentedViewInContainerView {
    return self.containerView ? self.containerView.bounds : CGRectMake(0.0, 0.0, 0.0, 0.0);
}

@end

@interface VNSettingsTransitionDelegate : NSObject <UIViewControllerTransitioningDelegate>
@end

@implementation VNSettingsTransitionDelegate

- (UIPresentationController *)presentationControllerForPresentedViewController:(UIViewController *)presented
                                                      presentingViewController:(UIViewController *)presenting
                                                          sourceViewController:(UIViewController *)source {
    return [[VNSettingsPresentationController alloc] initWithPresentedViewController:presented
                                                            presentingViewController:presenting];
}

- (id<UIViewControllerAnimatedTransitioning>)animationControllerForPresentedController:(UIViewController *)presented
                                                                   presentingController:(UIViewController *)presenting
                                                                       sourceController:(UIViewController *)source {
    VNJellyAnimator *a = [[VNJellyAnimator alloc] init];
    a.presenting = YES;
    return a;
}

- (id<UIViewControllerAnimatedTransitioning>)animationControllerForDismissedController:(UIViewController *)dismissed {
    VNJellyAnimator *a = [[VNJellyAnimator alloc] init];
    a.presenting = NO;
    return a;
}

@end

#pragma mark - 4) 흔들기 감지 · 설정 열기

static UIWindow *VNKeyWindowNow(void) {
    UIWindow *win = nil;
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                if (w.isKeyWindow) { win = w; break; }
            }
            if (win) break;
        }
    }
    if (!win) win = [UIApplication sharedApplication].keyWindow;
    return win;
}

static BOOL VNIsPresenting(void) {
    UIWindow *win = VNKeyWindowNow();
    UIViewController *vc = win.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return [vc isKindOfClass:[VNSettingsViewController class]] ||
           ([vc isKindOfClass:[UINavigationController class]] &&
            [((UINavigationController *)vc).topViewController isKindOfClass:[VNSettingsViewController class]]);
}

static UIViewController *VNTopViewController(void) {
    UIWindow *win = VNKeyWindowNow();
    UIViewController *vc = win.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

static void VNPresentSettings(void) {
    if (VNIsPresenting()) return;
    UIViewController *top = VNTopViewController();
    if (!top) return;

    if (VNBool(kKeyHaptics, YES)) {
        UIImpactFeedbackGenerator *g =
            [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
        [g impactOccurred];
    }

    // (v21) 설정 카드: UIModalPresentationCustom + 젤리 팝 전환 (전환 delegate 는 associated object 로 유지)
    VNSettingsViewController *settings = [[VNSettingsViewController alloc] initWithNibName:nil bundle:nil];
    settings.modalPresentationStyle = UIModalPresentationCustom;
    VNSettingsTransitionDelegate *td = [[VNSettingsTransitionDelegate alloc] init];
    objc_setAssociatedObject(settings, &kVNSettingsTransitionKey, td, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    settings.transitioningDelegate = td;
    [top presentViewController:settings animated:YES completion:nil];
}

static NSTimeInterval gLastShake = 0;
static void (*gOrigWindowMotion)(id, SEL, UIEventSubtype, UIEvent *) = NULL;
static void (*gOrigAppMotion)(id, SEL, UIEventSubtype, UIEvent *) = NULL;

static void VNWindowMotion(id self, SEL _cmd, UIEventSubtype subtype, UIEvent *event) {
    if (subtype == UIEventSubtypeMotionShake && VNBool(kKeyShakeMenu, YES)) {
        NSTimeInterval now = [NSDate date].timeIntervalSince1970;
        if (now - gLastShake > 0.8) {
            gLastShake = now;
            VNPresentSettings();
            return;
        }
    }
    if (gOrigWindowMotion) gOrigWindowMotion(self, _cmd, subtype, event);
}

static void VNAppMotion(id self, SEL _cmd, UIEventSubtype subtype, UIEvent *event) {
    if (subtype == UIEventSubtypeMotionShake && VNBool(kKeyShakeMenu, YES)) {
        NSTimeInterval now = [NSDate date].timeIntervalSince1970;
        if (now - gLastShake > 0.8) {
            gLastShake = now;
            VNPresentSettings();
            return;
        }
    }
    if (gOrigAppMotion) gOrigAppMotion(self, _cmd, subtype, event);
}

// UIResponder 에 선언된 motionEnded:withEvent: 를 UIWindow / UIApplication 에만
// "override" 로 얹는다. 슈퍼클래스(UIResponder) 구현은 건드리지 않는다.
static IMP VNAddOverride(Class cls, SEL sel, IMP newIMP) {
    Method inherited = class_getInstanceMethod(cls, sel);
    if (!inherited) return NULL;
    IMP superIMP = method_getImplementation(inherited);
    const char *types = method_getTypeEncoding(inherited);
    if (class_addMethod(cls, sel, newIMP, types)) {
        return superIMP;                  // 새로 얹었으니 원래(상속) 구현을 그대로 호출
    }
    // (v10) 여기서 class_getInstanceMethod 로 다시 찾은 Method 는 '클래스 자신의 것'이 아니라
    //        상속받은 것일 수 있다(예: Swift 셀이 didMoveToWindow 를 직접 구현하지 않은 경우).
    //        그 Method 에 method_setImplementation 을 하면 UIView/UITableViewCell 같은 상위 클래스의
    //        구현이 앱 전체에서 바뀌어 버린다(다른 모든 뷰의 didMoveToWindow 가 사라짐).
    //        → class_replaceMethod 는 '클래스 자신의 method list' 안에서만 교체/추가하므로 안전하다.
    //        (클래스가 자기 구현을 갖고 있었다면 superIMP 가 곧 그 구현이라 반환값도 그대로 맞다)
    class_replaceMethod(cls, sel, newIMP, types);
    return superIMP;
}

static void VNInstallShakeHooks(void) {
    SEL sel = @selector(motionEnded:withEvent:);
    gOrigWindowMotion = (void *)VNAddOverride([UIWindow class], sel, (IMP)VNWindowMotion);
    gOrigAppMotion    = (void *)VNAddOverride([UIApplication class], sel, (IMP)VNAppMotion);
    VNLog(@"[Vanish] shake hooks installed (window=%d app=%d)",
          gOrigWindowMotion != NULL, gOrigAppMotion != NULL);
}

#pragma mark - 4-b) 흔들기 없이 설정 여는 제스처 (상단 110pt 길게 누르기 · 세 손가락 두 번 탭)

// (v21) 흔들기 설정과 무관하게 설정카드를 여는 보조 제스처.
//   · 화면 상단 110pt 이내(내비게이션 바·상태 바 영역)를 0.6초 길게 누르기 (1손가락)
//   · 세 손가락으로 두 번 탭 (보조)
//   · cancelsTouchesInView = NO · delaysTouchesBegan = NO — 일반 탭·스크롤·말풍선 롱프레스를 가로채지 않는다.
//   · 상단 길게 누르기는 UIControl(내비게이션 바 버튼) 위 터치를 받지 않고, 110pt 아래 터치는 아예 받지 않는다
//     (shouldReceiveTouch 에서 걸러 말풍선 롱프레스·스크롤·터치와 충돌 자체가 없다).
//   · 생성 시점: constructor 가 아니라 윈도우가 준비된 뒤(UIWindowDidBecomeKey 알림/키 창 확인)에만 지연 생성한다.
static const CGFloat VNSettingsTopGestureHeight = 110.0;

@interface VNSettingsGestureManager : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, weak) UIWindow *attachedWindow;
@property (nonatomic, strong) UILongPressGestureRecognizer *topLongPress;
@property (nonatomic, strong) UITapGestureRecognizer *threeFingerDoubleTap;
+ (instancetype)sharedManager;
- (void)attachToWindow:(UIWindow *)window;
@end

@implementation VNSettingsGestureManager

+ (instancetype)sharedManager {
    static VNSettingsGestureManager *m = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ m = [[VNSettingsGestureManager alloc] init]; });
    return m;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        UILongPressGestureRecognizer *lp =
            [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleTopLongPress:)];
        lp.minimumPressDuration = 0.6;
        lp.allowableMovement = 12.0;
        lp.numberOfTouchesRequired = 1;
        lp.cancelsTouchesInView = NO;
        lp.delaysTouchesBegan = NO;
        lp.delaysTouchesEnded = NO;
        lp.delegate = self;
        _topLongPress = lp;

        UITapGestureRecognizer *tt =
            [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleThreeFingerDoubleTap:)];
        tt.numberOfTouchesRequired = 3;
        tt.numberOfTapsRequired = 2;
        tt.cancelsTouchesInView = NO;
        tt.delaysTouchesBegan = NO;
        tt.delaysTouchesEnded = NO;
        tt.delegate = self;
        _threeFingerDoubleTap = tt;
    }
    return self;
}

- (void)attachToWindow:(UIWindow *)window {
    if (![NSThread isMainThread] || !window || ![window isKindOfClass:[UIWindow class]]) return;
    if (self.attachedWindow == window && self.topLongPress.view == window) return;
    UIWindow *old = self.attachedWindow;
    if (old) {
        if (self.topLongPress.view == old) [old removeGestureRecognizer:self.topLongPress];
        if (self.threeFingerDoubleTap.view == old) [old removeGestureRecognizer:self.threeFingerDoubleTap];
    }
    self.attachedWindow = window;
    if (self.topLongPress.view != window) [window addGestureRecognizer:self.topLongPress];
    if (self.threeFingerDoubleTap.view != window) [window addGestureRecognizer:self.threeFingerDoubleTap];
    VNLog(@"[Vanish] settings open gestures attached (%@)",
          NSStringFromClass([window class]));
}

- (void)handleTopLongPress:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    UIWindow *w = self.attachedWindow ?: g.view.window;
    if (!w) return;
    CGPoint p = [g locationInView:w];
    if (p.y < 0.0 || p.y > VNSettingsTopGestureHeight) return;
    VNPresentSettings();
}

- (void)handleThreeFingerDoubleTap:(UITapGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateEnded) VNPresentSettings();
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)touch {
    if (!touch) return NO;
    if (g == self.topLongPress) {
        UIWindow *w = self.attachedWindow ?: touch.window;
        if (!w) return NO;
        CGPoint p = [touch locationInView:w];
        if (p.y < 0.0 || p.y > VNSettingsTopGestureHeight) return NO;   // 상단 110pt 이내만
        UIView *v = touch.view;
        int guard = 0;
        while (v && v != w && guard++ < 8) {
            if ([v isKindOfClass:[UIControl class]]) return NO;       // 내비게이션 바 버튼은 그대로 동작
            v = v.superview;
        }
        return YES;
    }
    if (VNTouchIsOnPopupOrControl(touch.view)) return NO;               // 팝업·알림·버튼 위 세 손가락 탭은 무시
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;   // 스크롤·탭·말풍선 롱프레스와 동시에 인식해도 서로 취소하지 않는다
}

@end

// (v21) 윈도우가 준비된 뒤에만 제스처 관리자를 만들고 키 창에 붙인다 — constructor 비용 0.
//   메인큐 블록에서는 알림 옵저버 1개만 등록하고, 실제 제스처 인식기 생성·부착은
//   0.4초 뒤(또는 새 창이 key 가 된 뒤)로 미뤄 앱 시작 첫 프레임 경로를 건드리지 않는다.
static id gSettingsGestureObserver = nil;
static BOOL gSettingsGestureAttachScheduled = NO;

static void VNScheduleSettingsGesturesAttach(void) {
    if (![NSThread isMainThread]) return;
    if (gSettingsGestureAttachScheduled) return;
    gSettingsGestureAttachScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        gSettingsGestureAttachScheduled = NO;
        UIWindow *w = VNKeyWindowNow();
        if (w) [[VNSettingsGestureManager sharedManager] attachToWindow:w];
    });
}

static void VNInstallSettingsOpenGestures(void) {
    if (![NSThread isMainThread]) return;
    if (!gSettingsGestureObserver) {
        gSettingsGestureObserver = [[NSNotificationCenter defaultCenter]
            addObserverForName:UIWindowDidBecomeKeyNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
                        VNScheduleSettingsGesturesAttach();
                    }];
    }
    VNScheduleSettingsGesturesAttach();
}

#pragma mark - 진입점

__attribute__((constructor))
static void VanishInit(void) {
    if (!VNIsKakaoTalk()) return;   // 라인·다른 앱에서는 아무 것도 하지 않는다

    // 기본값 1회 저장(설정 화면이 첫 실행에서도 일관되게 보이도록)
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if (![d objectForKey:kKeySetupDone]) {
        VNSetBool(kKeyAdsHidden, YES);
        VNSetBool(kKeyShakeMenu, YES);
        VNSetBool(kKeyHaptics, YES);
        VNSetBool(kKeyProjection, YES);
        VNSetBool(kKeyBadge, YES);
        [d setObject:@(1) forKey:kKeySetupDone];
        [d synchronize];
    }
    vnProjectionEnabled = VNBool(kKeyProjection, YES);
    vnBadgeEnabled = VNBool(kKeyBadge, YES);
    BOOL ads = VNBool(kKeyAdsHidden, YES);
    vnOpenChatCollapse = ads;

    // (final-fast) NSUserDefaults 에 저장된 삭제 (chatId, logId) 2,000건 로드는 constructor 에서 빼고
    //   아래 메인큐 블록 첫머리(VNHookMediaBadge 보다 먼저)로 옮겼다 — 앱 실행(콜드 스타트)을 막지 않는다.

    // (v4) 스플래시 지연 완화: constructor 에서는 꼭 필요한 것만 동기로 건다.
    //   ① SQLite GOT 리바인딩(GRDB/본문 두 이미지만, 이미지당 1회 스캔) — DB 열기 전에 필요해서 여기서 꼭 한다.
    //   ② 광고 로더/콜백 무력화 — 정적 C 표로 클래스 조회만. 배열/문자열 할당 없음.
    if (vnProjectionEnabled) { VNInstallSQLHooks(); }
    // (v5) 일반채팅 삭제 텍스트: 복호화 직후 배지를 붙이기 위해 KAODatabaseCrypto 클래스 메서드 훅.
    VNHookCryptoDecrypt();
    int adHooks = 0;
    if (ads) {
        adHooks = VNHideAds();
    }
    int callKitHook = VNInstallCallKitTestHook();   // (Undo 1.1-test)

    // 무거운 훅(흔들기 window/application 훅 · 미디어 배지 willDisplayCell 훅)과 요약 로그는
    // 메인큐로 미뤄 앱 실행(스플래시) 전에 동기로 블로킹하지 않게 한다.
    dispatch_async(dispatch_get_main_queue(), ^{
        // (final-fast) 삭제 저장소 로드 — 첫 채팅목록의 배지가 맞도록 VNHookMediaBadge() 보다 먼저.
        vn_deleted_store_load();
        VNHookMediaBadge();
        VNHookDeletion();          // (v17/v19/v20) 삭제 감지 훅 (notif 3종 · didDeletedMessage · UIWindow sendEvent · UIAlertAction)
        VNHookOpenChatsTable();
        VNHookChatList();
        VNInstallShakeHooks();
        // (v21) 흔들기 외 설정 열기 제스처 — 윈도우가 준비된 뒤에만 지연 설치(constructor 추가 비용 0).
        VNInstallSettingsOpenGestures();
        NSLog(@"[Vanish] Fast ready — ads hooks %d, sql GRDB %@ main %@, rebound %d, badge %@, decrypt %@, deletedIds %lu, callkit %d",
              adHooks, vnLaneGRDBReady ? @"ok" : @"skip", vnLaneMainReady ? @"ok" : @"skip",
              vnReboundSlots, vnBadgeEnabled ? @"on" : @"off", vnCryptHooked ? @"ok" : @"skip",
              (unsigned long)vn_deleted_store_count(), callKitHook);
    });
}
