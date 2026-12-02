// What a call asks the person, and how it answers: an approval comes up when
// the conversation is blocked on one (after waiting for its tool details, up
// to a limit), a question when she asked one; a card the person already
// answered elsewhere, or one about an approval the call no longer owns, is
// not drawn at all.

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/ui/chat/widgets/approval_card.dart';
import 'package:dsh_app/ui/chat/widgets/question_card.dart';
import 'package:dsh_app/ui/speech/call/call_ask.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../chat/support/harness.dart';
import '../chat/support/sample_chat.dart';

const _session = 's';

final _approval = ApprovalRequest(
  eventId: 'evt-approval-1',
  sessionId: _session,
  toolName: 'bash',
  callId: 'call-test',
  reason: 'run the auth tests outside the sandbox',
);

const _question = UserQuestionRequest(
  eventId: 'q1',
  sessionId: _session,
  questions: [UserQuestion(id: 'q', question: '继续吗?')],
);

final _zh = lookupL10n(AppLocale.zhCN);

Future<ChatHarness> _pump(
  WidgetTester tester,
  ChatState state, {
  CallApprovalTarget? target,
  void Function(ApprovalRequest, ModalRoute<Object?>)? onRiskRoute,
}) async {
  final harness = ChatHarness(states: {_session: state});
  await tester.pumpWidget(
    testApp(
      Scaffold(
        body: CallAsk(sessionId: _session, approvalTarget: target, onApprovalRiskRouteChanged: onRiskRoute),
      ),
      overrides: harness.overrides,
    ),
  );
  await tester.pump();
  return harness;
}

/// The approval's own tool call, its command already known.
ChatState _blocked({Set<String> autoAnswered = const {}}) => ChatState(
  loading: false,
  items: [
    tool(
      'call-test',
      'bash',
      {'command': 'flutter test test/auth'},
      status: ToolStatus.awaitingApproval,
      pending: _approval,
    ),
  ],
  approvals: [_approval],
  autoAnswered: autoAnswered,
);

void main() {
  setUpAll(loadTestFonts);
  // The risk confirmation reads (and writes) a silenced notice through
  // SharedPreferences; without a mock its await never completes.
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('nothing pending: nothing is drawn', (tester) async {
    await _pump(tester, const ChatState(loading: false));
    expect(find.byType(ApprovalCard), findsNothing);
    expect(find.byType(QuestionCard), findsNothing);
    expect(find.byKey(const ValueKey('nothing')), findsOneWidget);
  });

  testWidgets('an approval whose tool details are already here: the card is drawn at once', (tester) async {
    await _pump(tester, _blocked());
    expect(find.byType(ApprovalCard), findsOneWidget);
    expect(find.byKey(ValueKey('approval-${_approval.eventId}')), findsOneWidget);
    expect(find.textContaining('flutter test test/auth'), findsOneWidget, reason: 'the command is the card\'s body');
  });

  testWidgets('an approval still waiting for its tool details: the card comes up after the limit', (tester) async {
    final state = ChatState(
      loading: false,
      items: [tool('call-test', 'bash', const {}, status: ToolStatus.streaming)],
      approvals: [_approval],
    );
    await _pump(tester, state);
    expect(find.byType(ApprovalCard), findsNothing, reason: 'its command is still arriving');
    await tester.pump(CallAsk.detailWait);
    await tester.pump();
    expect(find.byType(ApprovalCard), findsOneWidget, reason: 'the request says enough by itself after the limit');
  });

  testWidgets('allowing answers the approval through the conversation', (tester) async {
    final harness = await _pump(tester, _blocked());
    await tester.tap(find.text(_zh.chatAllowOnce));
    await tester.pump();
    final responses = harness.controllers[_session]!.responses;
    expect(responses, hasLength(1));
    expect(responses.single.$1.eventId, _approval.eventId);
    expect(responses.single.$2, ApprovalDecision.allowOnce);
  });

  testWidgets('an approval the call no longer owns is not drawn', (tester) async {
    // The call captured another turn's approval.
    await _pump(tester, _blocked(), target: (eventId: 'evt-other', callId: 'call-test', isCurrent: () => true));
    expect(find.byType(ApprovalCard), findsNothing);
    // Or the one it captured belongs to a turn that has ended.
    await _pump(
      tester,
      _blocked(),
      target: (eventId: _approval.eventId, callId: _approval.callId, isCurrent: () => false),
    );
    expect(find.byType(ApprovalCard), findsNothing);
    // The same approval, still current: drawn.
    await _pump(
      tester,
      _blocked(),
      target: (eventId: _approval.eventId, callId: _approval.callId, isCurrent: () => true),
    );
    expect(find.byType(ApprovalCard), findsOneWidget);
  });

  testWidgets('an approval already answered elsewhere is not drawn again', (tester) async {
    await _pump(tester, _blocked(autoAnswered: {_approval.eventId}));
    expect(find.byType(ApprovalCard), findsNothing);
  });

  testWidgets('a question is drawn, and its answer goes back to the conversation', (tester) async {
    final harness = await _pump(tester, const ChatState(loading: false, questions: [_question]));
    expect(find.byType(QuestionCard), findsOneWidget);
    expect(find.byKey(ValueKey('question-${_question.eventId}')), findsOneWidget);
    await tester.enterText(find.byType(TextField), '好的');
    await tester.pump();
    await tester.tap(find.text(_zh.chatSubmit));
    await tester.pump();
    final answers = harness.controllers[_session]!.answers;
    expect(answers, hasLength(1));
    expect(answers.single.$1.eventId, _question.eventId);
    expect(answers.single.$2.single.custom, '好的');
  });

  testWidgets('a question is not offered while an approval is waiting', (tester) async {
    final state = ChatState(
      loading: false,
      items: [
        tool(
          'call-test',
          'bash',
          {'command': 'flutter test test/auth'},
          status: ToolStatus.awaitingApproval,
          pending: _approval,
        ),
      ],
      approvals: [_approval],
      questions: const [_question],
    );
    await _pump(tester, state);
    expect(find.byType(ApprovalCard), findsOneWidget);
    expect(find.byType(QuestionCard), findsNothing);
  });

  testWidgets('「本对话都允许」 asks for the risk confirmation and reports its route', (tester) async {
    ModalRoute<Object?>? route;
    await _pump(tester, _blocked(), onRiskRoute: (_, r) => route = r);
    await tester.tap(find.text(_zh.chatAllowForChat));
    await tester.pumpAndSettle();
    expect(route, isNotNull, reason: 'the risk sheet tells its owner which route is up');
  });
}
