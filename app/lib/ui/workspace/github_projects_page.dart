import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../runtime/runtime_state.dart';
import '../../state/connection_state.dart';
import '../../state/pull_request/pull_request_state.dart';
import '../../state/workshop_account_state.dart';
import '../../state/workspaces_state.dart';
import '../common/brief_notice.dart';
import '../common/list_page_row.dart';
import '../features/feature_widgets.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import '../workshop/workshop_sign_in.dart';

class GitHubProjectsPage extends ConsumerWidget {
  const GitHubProjectsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final account = ref.watch(pullRequestAccountProvider);
    final local = ref.watch(activeConnectionProvider.select((c) => c.value?.isLocal == true));
    return AppPage.list(
      title: l10n.githubProjects,
      children: [
        if (!local)
          const FeatureOffline()
        else if (account.phase == WorkshopAccountPhase.restoring)
          const FeatureLoading()
        else if (account.credential case final credential?)
          _Repositories(key: ObjectKey(credential), credential: credential, login: account.login!)
        else
          FeatureMessage(
            icon: AppIcons.code,
            title: l10n.pullRequestSignIn,
            body: l10n.githubProjectsLead,
            action: (
              l10n.pullRequestSignIn,
              () => showGitHubSignInSheet(
                context,
                account: pullRequestAccountProvider,
                title: l10n.pullRequestSignIn,
                lead: l10n.pullRequestSignInLead,
              ),
            ),
          ),
      ],
    );
  }
}

class _Repositories extends ConsumerStatefulWidget {
  const _Repositories({super.key, required this.credential, required this.login});
  final WorkshopAccountCredential credential;
  final String login;

  @override
  ConsumerState<_Repositories> createState() => _RepositoriesState();
}

class _RepositoriesState extends ConsumerState<_Repositories> {
  final _projects = <GitHubRepo, bool>{};
  int _page = 1;
  bool _more = true;
  bool _loading = false;
  GitHubFailure? _error;
  GitHubRepo? _cloning;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await ref.read(gitHubPullsProvider).repositories(_page);
      if (!mounted) return;
      for (final item in page) {
        _projects[item.repo] = item.private;
      }
      _page++;
      _more = page.length == 30;
    } on GitHubException catch (e) {
      if (!mounted) return;
      _error = e.failure;
      if (e.failure == GitHubFailure.unauthorized &&
          ref.read(pullRequestAccountProvider).credential == widget.credential) {
        await ref.read(pullRequestAccountProvider.notifier).markInvalid();
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _clone(GitHubRepo repo) async {
    final connection = ref.read(activeConnectionProvider).value;
    if (connection == null || !connection.isLocal || _cloning != null) return;
    final l10n = context.l10n;
    setState(() => _cloning = repo);
    String? path;
    try {
      path = await ref.read(runtimeBridgeProvider).cloneGitHubRepository('$repo', widget.credential.token);
      if (!mounted || !identical(connection, ref.read(activeConnectionProvider).value)) return;
      final workspace = await ref.read(workspacesProvider.notifier).add(path);
      if (!mounted || !identical(connection, ref.read(activeConnectionProvider).value)) return;
      await ref.read(workspacePrefsProvider.notifier).select(workspace.workspaceId);
      if (!mounted) return;
      showBriefNotice(context, l10n.remoteWorkspaceAdded(repo.name));
      Navigator.of(context).pop();
    } on Object catch (e) {
      if (!mounted) return;
      final message = switch (e) {
        PlatformException(code: 'github_exists') => l10n.githubExists,
        _ => path == null ? l10n.githubCloneFailed : l10n.githubAddFailed(path),
      };
      showBriefNotice(context, message);
    } finally {
      if (mounted) setState(() => _cloning = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return PopScope(
      canPop: _cloning == null,
      child: Column(
        children: [
          ListPageRow(
            icon: AppIcons.code,
            title: '@${widget.login}',
            trailing: TextButton(
              onPressed: _cloning != null
                  ? null
                  : () async {
                      try {
                        await ref.read(pullRequestAccountProvider.notifier).signOut();
                      } on Object {
                        if (context.mounted) showBriefNotice(context, l10n.commonFailed);
                      }
                    },
              child: Text(l10n.pullRequestSignOut),
            ),
          ),
          if (_projects.isNotEmpty)
            ListPageCard(
              children: [
                for (final entry in _projects.entries)
                  ListPageRow(
                    title: '${entry.key}',
                    titleMaxLines: 2,
                    subtitle: entry.value ? l10n.githubPrivate : l10n.githubPublic,
                    trailing: _cloning == entry.key
                        ? SizedBox.square(
                            dimension: 22,
                            child: CircularProgressIndicator(semanticsLabel: l10n.githubCloning),
                          )
                        : IconButton(
                            icon: const Icon(AppIcons.download),
                            tooltip: l10n.githubClone,
                            onPressed: _cloning == null ? () => _clone(entry.key) : null,
                          ),
                  ),
              ],
            ),
          if (_loading)
            const FeatureLoading()
          else if (_error != null)
            FeatureMessage(
              icon: AppIcons.error,
              title: _error == GitHubFailure.rateLimited ? l10n.pullRequestRateLimitedValue : l10n.commonFailed,
              action: (l10n.commonRetry, _load),
            )
          else if (_projects.isEmpty)
            FeatureMessage(icon: AppIcons.code, title: l10n.githubEmpty)
          else if (_more)
            TextButton(onPressed: _load, child: Text(l10n.githubMore)),
        ],
      ),
    );
  }
}
