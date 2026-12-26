import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../hid/keymap.dart';
import '../link/link_controller.dart';
import '../link/link_crypto.dart';
import '../link/link_models.dart';
import '../l10n/ghost_l10n.dart';
import '../main.dart';
import '../state/app_controller.dart';
import 'settings_screen.dart';
import 'widgets/layout_selector.dart';
import 'widgets/qr_code_view.dart';

class LinkScreen extends StatefulWidget {
  const LinkScreen({
    super.key,
    required this.controller,
    this.initialJoinInput,
    this.initialTabIndex = 0,
  });

  final AppController controller;
  final String? initialJoinInput;
  final int initialTabIndex;

  @override
  State<LinkScreen> createState() => _LinkScreenState();
}

class _LinkScreenState extends State<LinkScreen> {
  late int _tabIndex;

  // Quick Link
  late final TextEditingController _joinCodeCtrl;
  late final TextEditingController _guestNameCtrl;

  // Friends / Auth
  bool _registerMode = false;
  final _authNameCtrl = TextEditingController();
  final _authEmailCtrl = TextEditingController();
  final _authPassCtrl = TextEditingController();
  final _otpCodeCtrl = TextEditingController();
  bool _obscureAuthPass = true;

  // Server
  late final TextEditingController _serverUrlCtrl;
  late final TextEditingController _accessKeyCtrl;
  bool _obscureAccessKey = true;
  bool _testingServer = false;

  // Active remote client typing
  final _remoteTextCtrl = TextEditingController();
  bool _obscureRemoteText = true;
  bool _pressEnter = true;
  bool _clearAfterSend = true;
  bool _sendingRemote = false;
  String? _selectedLayoutId;

  StreamSubscription<String>? _statusSub;

  @override
  void initState() {
    super.initState();
    _tabIndex = widget.initialTabIndex.clamp(0, 2);
    _joinCodeCtrl = TextEditingController(text: widget.initialJoinInput ?? '');
    _guestNameCtrl =
        TextEditingController(text: widget.controller.link.guestDisplayName);
    _serverUrlCtrl =
        TextEditingController(text: widget.controller.link.serverUrl);
    _accessKeyCtrl =
        TextEditingController(text: widget.controller.link.accessKey);
    _pressEnter = widget.controller.settings.pressEnterAfterTyping;

    _statusSub = widget.controller.link.onStatusEvent.listen((msg) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    });
    unawaited(
      widget.controller.link.syncNow(minInterval: const Duration(seconds: 10)),
    );
  }

  @override
  void dispose() {
    _statusSub?.cancel();
    _joinCodeCtrl.dispose();
    _guestNameCtrl.dispose();
    _authNameCtrl.dispose();
    _authEmailCtrl.dispose();
    _authPassCtrl.dispose();
    _otpCodeCtrl.dispose();
    _serverUrlCtrl.dispose();
    _accessKeyCtrl.dispose();
    _remoteTextCtrl.dispose();
    super.dispose();
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _ensureServerConfiguredOrGuide() async {
    final link = widget.controller.link;
    if (link.serverUrl.isNotEmpty) return;
    setState(() => _tabIndex = 2);
    throw StateError('Enter your GHOST Relay Server URL under the Server tab first');
  }

  Future<void> _createOneTimeRoom() async {
    try {
      await _ensureServerConfiguredOrGuide();
      await widget.controller.link.createGuestRoom();
    } catch (e) {
      _snack(e.toString());
    }
  }

  Future<void> _joinOneTimeRoom() async {
    try {
      final raw = _joinCodeCtrl.text.trim();
      if (raw.isEmpty) {
        _snack('Enter a room code or paste a ghost://link URI');
        return;
      }
      final parsed = LinkDeepLink.tryParse(raw);
      if (parsed == null) {
        _snack('Invalid 8-character code or ghost://link URI');
        return;
      }
      if (parsed.serverUrl == null) {
        await _ensureServerConfiguredOrGuide();
      }
      await widget.controller.link.joinGuestRoom(
        codeOrUri: raw,
        guestName: _guestNameCtrl.text.trim(),
      );
      if (mounted && _serverUrlCtrl.text != widget.controller.link.serverUrl) {
        _serverUrlCtrl.text = widget.controller.link.serverUrl;
      }
    } catch (e) {
      _snack(e.toString());
    }
  }

  Future<void> _submitAuth() async {
    try {
      await _ensureServerConfiguredOrGuide();
      final link = widget.controller.link;
      if (_registerMode) {
        await link.register(
          name: _authNameCtrl.text,
          email: _authEmailCtrl.text,
          password: _authPassCtrl.text,
        );
      } else {
        await link.login(
          email: _authEmailCtrl.text,
          password: _authPassCtrl.text,
        );
      }
      _authPassCtrl.clear();
    } catch (e) {
      _snack(e.toString());
    }
  }

  Future<void> _submitVerifyEmail() async {
    final code = _otpCodeCtrl.text.trim();
    if (code.length != 6) {
      _snack('Enter the 6-digit verification code');
      return;
    }
    try {
      await widget.controller.link.verifyEmailCode(code);
      _otpCodeCtrl.clear();
    } catch (e) {
      _snack(e.toString());
    }
  }

  Future<void> _resendVerificationCode() async {
    try {
      await widget.controller.link.resendVerificationCode();
    } catch (e) {
      _snack(e.toString());
    }
  }

  Future<void> _showAddFriendDialog() async {
    final emailCtrl = TextEditingController();
    final submitted = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add Friend / Teammate'),
        content: TextField(
          controller: emailCtrl,
          autofocus: true,
          keyboardType: TextInputType.emailAddress,
          decoration: const InputDecoration(
            labelText: 'Account Email',
            hintText: 'colleague@company.com',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, emailCtrl.text.trim()),
            child: const Text('Send Invite'),
          ),
        ],
      ),
    );
    emailCtrl.dispose();
    if (submitted == null || submitted.isEmpty) return;
    try {
      final status = await widget.controller.link.sendFriendRequest(submitted);
      _snack(status == 'accepted'
          ? 'Friend added!'
          : 'Friend invite sent to $submitted');
    } catch (e) {
      _snack(e.toString());
    }
  }

  Future<void> _showSafetyNumberDialog(LinkFriend friend) async {
    final id = widget.controller.link.identity;
    if (id == null) return;
    final sn = await LinkIdentity.computeSafetyNumber(
      id.publicKeyBase64,
      friend.publicKey,
    );
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Safety Number · ${friend.name}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Compare this code with your friend out-of-band (voice/chat) to verify end-to-end encryption keys:',
              style: TextStyle(fontSize: 13, color: GhostColors.textSecondary),
            ),
            const SizedBox(height: 16),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: GhostColors.surfaceHigh,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: GhostColors.border),
              ),
              child: Column(
                children: [
                  Text(
                    '${sn.sas6.substring(0, 3)} ${sn.sas6.substring(3)}',
                    style: const TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 4,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'ID ${sn.hex8}',
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  Future<void> _sendRemoteText() async {
    final text = _remoteTextCtrl.text;
    if (text.isEmpty) return;

    final ctrl = widget.controller;
    final remoteDefaultId = ctrl.link.remoteCapabilities?.defaultLayout;
    final activeLayoutId = _selectedLayoutId ??
        (remoteDefaultId != null &&
                ctrl.enabledLayouts.any((l) => l.id == remoteDefaultId)
            ? remoteDefaultId
            : ctrl.defaultLayout.id);
    final layout = ctrl.layoutById(activeLayoutId);
    final encoded = HidKeymap.encodeText(text, layout, pressEnter: _pressEnter);

    if (encoded.hasUnmappable) {
      _snack(
        'Unsupported character(s) for ${layout.name}: ${encoded.unmappableChars.join(' ')}',
      );
      return;
    }
    if (encoded.keystrokes.length > 512) {
      _snack('Text exceeds 512 keystroke limit (${encoded.keystrokes.length})');
      return;
    }

    setState(() => _sendingRemote = true);
    try {
      final res = await ctrl.link.sendRemoteKeystrokes(
        encoded.keystrokes,
        delayMs: ctrl.settings.keystrokeDelayMs,
      );
      if (res.status == LinkAckStatus.ok && _clearAfterSend) {
        _remoteTextCtrl.clear();
      }
      _snack(res.detail.isNotEmpty ? res.detail : LinkAckStatus.label(res.status));
    } catch (e) {
      _snack(e.toString());
    } finally {
      if (mounted) setState(() => _sendingRemote = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(context.l10n.t('link_title')),
        actions: [
          if (widget.controller.link.phase != LinkConnectionPhase.idle)
            TextButton.icon(
              onPressed: () => widget.controller.link.disconnectActiveSession(),
              icon: const Icon(Icons.link_off_rounded,
                  size: 18, color: GhostColors.danger),
              label: const Text(
                'Stop',
                style: TextStyle(color: GhostColors.danger),
              ),
            ),
        ],
      ),
      body: ListenableBuilder(
        listenable: widget.controller,
        builder: (context, _) {
          final link = widget.controller.link;
          if (link.activeRole == LinkRole.client &&
              link.phase != LinkConnectionPhase.idle) {
            return _buildRemoteClientView(link);
          }

          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (link.updateRequiredMessage != null) ...[
                _buildUpdateRequiredCard(link),
                const SizedBox(height: 16),
              ],
              if (link.activeRole == LinkRole.host &&
                  link.phase != LinkConnectionPhase.idle) ...[
                _buildActiveHostCard(link),
                const SizedBox(height: 16),
              ],
              SegmentedButton<int>(
                segments: const [
                  ButtonSegment(
                    value: 0,
                    icon: Icon(Icons.qr_code_rounded, size: 18),
                    label: Text('Quick Link'),
                  ),
                  ButtonSegment(
                    value: 1,
                    icon: Icon(Icons.group_outlined, size: 18),
                    label: Text('Friends'),
                  ),
                  ButtonSegment(
                    value: 2,
                    icon: Icon(Icons.dns_outlined, size: 18),
                    label: Text('Server'),
                  ),
                ],
                selected: {_tabIndex},
                onSelectionChanged: (s) => setState(() => _tabIndex = s.first),
              ),
              const SizedBox(height: 16),
              if (_tabIndex == 0) _buildQuickLinkTab(link),
              if (_tabIndex == 1) _buildFriendsTab(link),
              if (_tabIndex == 2) _buildServerTab(link),
            ],
          );
        },
      ),
    );
  }

  Widget _buildActiveHostCard(LinkController link) {
    final room = link.activeRoom;
    final deepLink = link.activeDeepLinkString;
    final sas = link.sessionSas;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.shield_rounded, color: GhostColors.ready, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    switch (link.phase) {
                      LinkConnectionPhase.waitingPeer =>
                        'Waiting for guest to join…',
                      LinkConnectionPhase.handshaking =>
                        'Establishing E2EE keys…',
                      LinkConnectionPhase.awaitingApproval =>
                        'Approve ${link.activePeerName ?? "Guest"}?',
                      LinkConnectionPhase.connected =>
                        'Blind-Type Bridge Active · ${link.activePeerName ?? "Peer"}',
                      LinkConnectionPhase.idle => '',
                    },
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            if (room != null && link.phase == LinkConnectionPhase.waitingPeer) ...[
              const SizedBox(height: 14),
              if (deepLink != null)
                Center(child: QrCodeView(data: deepLink, size: 188)),
              const SizedBox(height: 14),
              Center(
                child: SelectableText(
                  room.roomCode,
                  style: const TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 3.5,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: room.roomCode));
                        _snack('Room code copied');
                      },
                      icon: const Icon(Icons.copy_rounded, size: 16),
                      label: const Text('Copy Code'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  if (deepLink != null)
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: deepLink));
                          _snack('Invite link copied');
                        },
                        icon: const Icon(Icons.link_rounded, size: 16),
                        label: const Text('Copy Link'),
                      ),
                    ),
                ],
              ),
            ],
            if (sas != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: GhostColors.surfaceHigh,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: GhostColors.border),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Session SAS: ${sas.substring(0, 3)} ${sas.substring(3)}',
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      '${link.blindPacketsTyped} typed',
                      style: const TextStyle(
                        fontSize: 12,
                        color: GhostColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: GhostColors.danger,
                  side: const BorderSide(color: GhostColors.danger),
                ),
                onPressed: link.disconnectActiveSession,
                icon: const Icon(Icons.stop_circle_outlined, size: 18),
                label: const Text('End Remote Session'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQuickLinkTab(LinkController link) {
    final hasDongle = widget.controller.connectedDevices.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Share My Dongle (One-Time Code)',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                Text(
                  hasDongle
                      ? 'Generate a single-use E2EE code or QR. No account required — you approve typing with a 6-digit SAS.'
                      : 'Connect your GHOST Dongle via BLE first to host a one-time remote session.',
                  style: const TextStyle(
                    fontSize: 12,
                    color: GhostColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: (hasDongle && !link.busy)
                        ? _createOneTimeRoom
                        : null,
                    icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                    label: const Text('Create One-Time Link'),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Connect to a Remote Dongle',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Enter an 8-character code (ABCD-EFGH) or paste a ghost://link invite.',
                  style: TextStyle(
                    fontSize: 12,
                    color: GhostColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _joinCodeCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Room Code or ghost://link URI',
                    hintText: 'ABCD-EFGH',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _guestNameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Your Display Name',
                    hintText: 'IT Support',
                  ),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: link.busy ? null : _joinOneTimeRoom,
                    icon: const Icon(Icons.login_rounded, size: 18),
                    label: Text(link.busy ? 'Connecting…' : 'Join Remote Dongle'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildFriendsTab(LinkController link) {
    if (!link.isSignedIn) {
      final pendingEmail = link.pendingVerificationEmail;
      if (pendingEmail != null) {
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Verify Your Email',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                Text(
                  'Enter the 6-digit verification code sent to $pendingEmail.',
                  style: const TextStyle(
                    fontSize: 12,
                    color: GhostColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _otpCodeCtrl,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 22,
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w700,
                    letterSpacing: 6,
                  ),
                  decoration: const InputDecoration(
                    labelText: '6-digit code',
                    counterText: '',
                  ),
                ),
                const SizedBox(height: 14),
                FilledButton(
                  onPressed: link.busy ? null : _submitVerifyEmail,
                  child: const Text('Verify & Sign In'),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: link.busy ? null : _resendVerificationCode,
                        child: const Text('Resend Code'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      onPressed: link.busy
                          ? null
                          : () {
                              _otpCodeCtrl.clear();
                              link.clearPendingVerification();
                            },
                      child: const Text('Change Email'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      }

      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _registerMode ? 'Create GHOST Link Account' : 'Sign In to GHOST Link',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              const Text(
                'Add trusted friends or teammates by email and invite them directly or allow auto-connect.',
                style: TextStyle(fontSize: 12, color: GhostColors.textSecondary),
              ),
              const SizedBox(height: 14),
              if (_registerMode) ...[
                TextField(
                  controller: _authNameCtrl,
                  decoration: const InputDecoration(labelText: 'Display Name'),
                ),
                const SizedBox(height: 10),
              ],
              TextField(
                controller: _authEmailCtrl,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Email'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _authPassCtrl,
                obscureText: _obscureAuthPass,
                decoration: InputDecoration(
                  labelText: 'Password (min 8 characters)',
                  suffixIcon: IconButton(
                    icon: Icon(_obscureAuthPass
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined),
                    onPressed: () =>
                        setState(() => _obscureAuthPass = !_obscureAuthPass),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              FilledButton(
                onPressed: link.busy ? null : _submitAuth,
                child: Text(_registerMode ? 'Create Account' : 'Sign In'),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () =>
                    setState(() => _registerMode = !_registerMode),
                child: Text(_registerMode
                    ? 'Already have an account? Sign In'
                    : 'Need an account? Register'),
              ),
            ],
          ),
        ),
      );
    }

    final hasDongle = widget.controller.connectedDevices.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: link.isInboxConnected
                        ? GhostColors.ready
                        : GhostColors.warning,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        link.isInboxConnected
                            ? 'Live sync active'
                            : 'Reconnecting live sync…',
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        hasDongle
                            ? '${widget.controller.connectedDevices.first.displayName} ready — tap Invite on any friend'
                            : 'Connect a GHOST Dongle to invite friends',
                        style: const TextStyle(
                          fontSize: 12,
                          color: GhostColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: _showAddFriendDialog,
                icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
                label: const Text('Add Friend'),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.outlined(
              tooltip: 'Refresh friends',
              onPressed: () => link.refreshFriends().catchError((e) {
                _snack(e.toString());
              }),
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        if (link.incomingRequests.isNotEmpty) ...[
          const SizedBox(height: 16),
          const Text(
            'Incoming Invites',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: GhostColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          for (final req in link.incomingRequests)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Card(
                child: ListTile(
                  title: Text(req.name),
                  subtitle: Text(
                    req.email,
                    style: const TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Decline',
                        onPressed: () => link.removeFriend(req.friendshipId),
                        icon: const Icon(Icons.close_rounded),
                      ),
                      FilledButton(
                        onPressed: () =>
                            link.acceptFriendRequest(req.friendshipId),
                        child: const Text('Accept'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
        const SizedBox(height: 16),
        const Text(
          'Trusted Contacts',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: GhostColors.textSecondary,
          ),
        ),
        const SizedBox(height: 8),
        if (link.friends.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'No friends added yet. Invite a friend or teammate by their account email.',
                style: TextStyle(fontSize: 13, color: GhostColors.textSecondary),
              ),
            ),
          )
        else
          for (final f in link.friends)
            _buildFriendCard(link, f, hasDongle),
      ],
    );
  }

  Widget _buildFriendCard(
    LinkController link,
    LinkFriend f,
    bool hasDongle,
  ) {
    final pendingInvite = link.pendingInviteFrom(f.userId);
    final showActions = pendingInvite != null || hasDongle || f.hosting;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: f.hosting
                          ? GhostColors.ready
                          : (f.online
                              ? GhostColors.warning
                              : GhostColors.textSecondary),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          f.name,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          pendingInvite != null
                              ? 'Invited you to ${pendingInvite.dongleName}'
                              : f.hosting
                                  ? 'Dongle ready (${f.hostingDongleName ?? "GHOST Dongle"})'
                                  : (f.online ? 'Online' : f.email),
                          style: TextStyle(
                            fontSize: 12,
                            color: (pendingInvite != null || f.hosting)
                                ? GhostColors.ready
                                : GhostColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (showActions) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (pendingInvite != null) ...[
                      FilledButton.icon(
                        onPressed: link.busy
                            ? null
                            : () async {
                                try {
                                  await link.acceptIncomingInvite(pendingInvite);
                                } catch (e) {
                                  _snack(e.toString());
                                }
                              },
                        icon: const Icon(Icons.login_rounded, size: 16),
                        label: const Text('Accept Invite'),
                      ),
                      IconButton(
                        tooltip: 'Decline invite',
                        onPressed: link.busy
                            ? null
                            : () => link.declineIncomingInvite(pendingInvite),
                        icon: const Icon(Icons.close_rounded, size: 18),
                      ),
                    ],
                    if (hasDongle)
                      OutlinedButton.icon(
                        onPressed: link.busy
                            ? null
                            : () async {
                                try {
                                  await link.inviteFriend(f);
                                } catch (e) {
                                  _snack(e.toString());
                                }
                              },
                        icon: const Icon(Icons.send_rounded, size: 16),
                        label: const Text('Invite'),
                      ),
                    if (f.hosting)
                      FilledButton(
                        onPressed: link.busy
                            ? null
                            : () async {
                                try {
                                  await link.connectToFriend(f);
                                } catch (e) {
                                  _snack(e.toString());
                                }
                              },
                        child: const Text('Connect'),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              const Divider(height: 16),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text(
                  'Always Allow Typing on My Dongle',
                  style: TextStyle(fontSize: 13),
                ),
                subtitle: Text(
                  f.theyAllowMe
                      ? 'They also granted you auto-connect'
                      : 'Ask me each time unless enabled',
                  style: const TextStyle(
                    fontSize: 11,
                    color: GhostColors.textSecondary,
                  ),
                ),
                value: f.iAllowThem,
                onChanged: (v) async {
                  try {
                    await link.setFriendAlwaysAllow(f.friendshipId, v);
                  } catch (e) {
                    _snack(e.toString());
                  }
                },
              ),
              Row(
                children: [
                  TextButton.icon(
                    onPressed: () => _showSafetyNumberDialog(f),
                    icon: const Icon(Icons.verified_user_outlined, size: 16),
                    label: const Text('Safety Number'),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: GhostColors.danger,
                    ),
                    onPressed: () => link.removeFriend(f.friendshipId),
                    icon: const Icon(Icons.delete_outline_rounded, size: 16),
                    label: const Text('Remove'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildUpdateRequiredCard(LinkController link) {
    return Card(
      color: GhostColors.surfaceHigh,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: GhostColors.warning),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.system_update_rounded,
                    color: GhostColors.warning, size: 20),
                SizedBox(width: 8),
                Text(
                  'App Update Required',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: GhostColors.warning,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              link.updateRequiredMessage ?? 'Please update GHOST App.',
              style: const TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                FilledButton.icon(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => SettingsScreen(
                          controller: widget.controller,
                          initialTabIndex: 3,
                        ),
                      ),
                    );
                  },
                  icon: const Icon(Icons.download_rounded, size: 16),
                  label: const Text('Open App Update'),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: link.busy
                      ? null
                      : () => link.syncNow(checkInboxHealth: true),
                  child: const Text('Retry'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _formatVersionPolicy(LinkVersionPolicy p) {
    if (p.status == 'disabled' || p.mode == 'disabled') {
      return 'App version check: Disabled (any version allowed)';
    }
    if (p.status == 'github_auth_required') {
      return 'App version check: GitHub token needed for private repo (${p.repo})';
    }
    if (p.status != 'enforcing' || p.requiredVersion == null) {
      return 'App version check: ${p.status} (${p.mode})';
    }
    final op = p.match == 'exact' ? '==' : '>=';
    final preNote = p.match == 'exact'
        ? 'exact match'
        : (p.allowPrereleaseClients ? 'betas allowed' : 'stable only');
    return 'Required app: $op v${p.requiredVersion} · $preNote · source: ${p.mode}';
  }

  Widget _buildServerTab(LinkController link) {
    final health = link.healthInfo;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Relay Server Endpoint',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Works identically with your free Cloudflare Worker URL (https://...workers.dev) or a private self-hosted Rust Docker server (https://relay.company.com). End-to-end encrypted — the server never sees your keystrokes.',
                  style: TextStyle(
                    fontSize: 12,
                    color: GhostColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _serverUrlCtrl,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(
                    labelText: 'Server URL',
                    hintText: LinkController.defaultServerUrl,
                    suffixIcon: _serverUrlCtrl.text.trim() !=
                            LinkController.defaultServerUrl
                        ? TextButton(
                            onPressed: () async {
                              _serverUrlCtrl.text =
                                  LinkController.defaultServerUrl;
                              await link
                                  .setServerUrl(LinkController.defaultServerUrl);
                              _snack('Reset to default GHOST server');
                            },
                            child: const Text('Default'),
                          )
                        : null,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _accessKeyCtrl,
                  obscureText: _obscureAccessKey,
                  decoration: InputDecoration(
                    labelText: 'Server Access Key (Optional)',
                    hintText: link.isUsingBuiltInDefaultKey
                        ? 'Using built-in key for default server'
                        : 'Required if GHOST_ACCESS_KEY is set on server',
                    helperText: link.isUsingBuiltInDefaultKey
                        ? 'Built-in key active for default server (leave empty or override)'
                        : null,
                    helperMaxLines: 2,
                    suffixIcon: IconButton(
                      icon: Icon(_obscureAccessKey
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined),
                      onPressed: () =>
                          setState(() => _obscureAccessKey = !_obscureAccessKey),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () async {
                          await link.setServerUrl(_serverUrlCtrl.text);
                          await link.setAccessKey(_accessKeyCtrl.text);
                          _snack('Server settings saved');
                        },
                        child: const Text('Save'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        onPressed: _testingServer
                            ? null
                            : () async {
                                setState(() => _testingServer = true);
                                try {
                                  await link.setAccessKey(_accessKeyCtrl.text);
                                  final h = await link
                                      .testConnection(_serverUrlCtrl.text);
                                  _snack('Connected to ${h.server} v${h.version}');
                                } catch (e) {
                                  _snack(e.toString());
                                } finally {
                                  if (mounted) {
                                    setState(() => _testingServer = false);
                                  }
                                }
                              },
                        child: Text(_testingServer ? 'Testing…' : 'Test Server'),
                      ),
                    ),
                  ],
                ),
                if (health != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    'OK · ${health.server} v${health.version}'
                    '${health.accessKeyRequired ? " · Access key protected" : ""}'
                    '${!health.registrationOpen ? " · Registration closed" : ""}',
                    style: const TextStyle(
                      fontSize: 12,
                      color: GhostColors.ready,
                    ),
                  ),
                  if (health.versionPolicy != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      _formatVersionPolicy(health.versionPolicy!),
                      style: const TextStyle(
                        fontSize: 11,
                        color: GhostColors.textSecondary,
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Device Identity Key (Ed25519)',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                Text(
                  link.identity?.shortFingerprint ?? 'Loading…',
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (link.isSignedIn) ...[
                  const Divider(height: 24),
                  Text(
                    'Signed in as ${link.currentUser!.name} (${link.currentUser!.email})',
                    style: const TextStyle(
                      fontSize: 13,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: link.logout,
                      icon: const Icon(Icons.logout_rounded, size: 18),
                      label: const Text('Sign Out'),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildRemoteClientView(LinkController link) {
    final ctrl = widget.controller;
    final caps = link.remoteCapabilities;
    final sas = link.sessionSas;
    final layouts = ctrl.enabledLayouts;
    final remoteDefault = caps?.defaultLayout;
    final effectiveLayoutId = _selectedLayoutId ??
        (remoteDefault != null && layouts.any((l) => l.id == remoteDefault)
            ? remoteDefault
            : ctrl.defaultLayout.id);

    final statusTitle = switch (link.phase) {
      LinkConnectionPhase.awaitingApproval =>
        'Waiting for ${link.activePeerName ?? "host"} to approve…',
      LinkConnectionPhase.handshaking =>
        'Verifying E2EE handshake…',
      LinkConnectionPhase.connected =>
        'Blind-Type Ready · ${link.activePeerName ?? "Remote Dongle"}',
      _ => 'Connecting…',
    };

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      link.isSessionE2eeReady
                          ? Icons.lock_rounded
                          : Icons.hourglass_top_rounded,
                      size: 20,
                      color: link.isSessionE2eeReady
                          ? GhostColors.ready
                          : GhostColors.warning,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        statusTitle,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (caps != null)
                  Text(
                    'Dongle: ${caps.dongleName} · USB ${caps.usbReady ? "Ready" : "Not Connected"}',
                    style: TextStyle(
                      fontSize: 12,
                      color: caps.usbReady
                          ? GhostColors.ready
                          : GhostColors.warning,
                    ),
                  ),
                if (sas != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Verify SAS with peer: ${sas.substring(0, 3)} ${sas.substring(3)}',
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 13,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        const Text(
          'Remote PC Keyboard Layout',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: GhostColors.textSecondary,
          ),
        ),
        const SizedBox(height: 8),
        LayoutSelector(
          layouts: layouts,
          selectedId: effectiveLayoutId,
          onChanged: (id) => setState(() => _selectedLayoutId = id),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _remoteTextCtrl,
          obscureText: _obscureRemoteText,
          maxLines: _obscureRemoteText ? 1 : 4,
          decoration: InputDecoration(
            labelText: 'Password or Text to Blind-Type',
            hintText: 'Pre-encoded to HID keycodes before E2EE',
            suffixIcon: IconButton(
              icon: Icon(_obscureRemoteText
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined),
              onPressed: () =>
                  setState(() => _obscureRemoteText = !_obscureRemoteText),
            ),
          ),
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Press Enter after typing'),
          value: _pressEnter,
          onChanged: (v) => setState(() => _pressEnter = v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Clear input field after sending'),
          value: _clearAfterSend,
          onChanged: (v) => setState(() => _clearAfterSend = v),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: (link.isSessionE2eeReady && !_sendingRemote)
                    ? _sendRemoteText
                    : null,
                icon: const Icon(Icons.keyboard_alt_outlined, size: 18),
                label: Text(_sendingRemote ? 'Sending…' : 'Blind-Type ->'),
              ),
            ),
            const SizedBox(width: 10),
            IconButton.outlined(
              tooltip: 'Abort remote typing',
              onPressed: link.isSessionE2eeReady ? link.sendRemoteAbort : null,
              icon: const Icon(Icons.stop_rounded),
            ),
          ],
        ),
        const SizedBox(height: 14),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: GhostColors.danger,
            side: const BorderSide(color: GhostColors.danger),
          ),
          onPressed: link.disconnectActiveSession,
          icon: const Icon(Icons.link_off_rounded, size: 18),
          label: const Text('Disconnect Remote Session'),
        ),
      ],
    );
  }
}
