import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dsh_client/dsh_client.dart';

/// Agent identities share one DSH session and transcript. The Host currently
/// owns execution routing; this provider tracks the selected UI identity.
enum ConversationAgent { codex, claude, deepSeekHarness }

extension ConversationAgentLabel on ConversationAgent {
  String get label => switch (this) {
    ConversationAgent.codex => 'Codex',
    ConversationAgent.claude => 'Claude',
    ConversationAgent.deepSeekHarness => 'DeepSeek Harness',
  };
}

class ConversationAgentController extends Notifier<ConversationAgent> {
  ConversationAgentController(this.sessionId);

  final String sessionId;

  @override
  ConversationAgent build() => ConversationAgent.deepSeekHarness;

  void select(ConversationAgent agent) => state = agent;
}

final conversationAgentProvider = NotifierProvider.family<ConversationAgentController, ConversationAgent, String>(
  ConversationAgentController.new,
);

class NewChatAgentController extends Notifier<ConversationAgent> {
  @override
  ConversationAgent build() => ConversationAgent.deepSeekHarness;

  void select(ConversationAgent agent) => state = agent;
}

final newChatAgentProvider = NotifierProvider<NewChatAgentController, ConversationAgent>(NewChatAgentController.new);

const hiveModelSelection = ModelSelection(provider: 'ai-shifuf', model: 'gpt-6.1-sol-jihe');
