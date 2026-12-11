// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Lightweight in-process SSH-2.0 loopback test server using dartssh2's KEX,
// cipher, MAC, and message codecs so transport tests exercise real sockets,
// multi-round keyboard-interactive exchanges, host-key rotation, and silent peers
// deterministically without OS sshd/PAM dependencies.

// ignore_for_file: implementation_imports

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show max;
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:dartssh2/src/kex/kex_x25519.dart';
import 'package:dartssh2/src/message/msg_channel.dart';
import 'package:dartssh2/src/message/msg_kex.dart';
import 'package:dartssh2/src/message/msg_kex_ecdh.dart';
import 'package:dartssh2/src/message/msg_service.dart';
import 'package:dartssh2/src/message/msg_userauth.dart';
import 'package:dartssh2/src/ssh_kex_utils.dart';
import 'package:dartssh2/src/ssh_message.dart';
import 'package:dartssh2/src/ssh_packet.dart';
import 'package:dartssh2/src/utils/chunk_buffer.dart';
import 'package:dartssh2/src/utils/cipher_ext.dart';
import 'package:dartssh2/src/utils/int.dart';

class LoopbackKbRound {
  final String name;
  final String instruction;
  final List<SSHUserInfoPrompt> prompts;
  final bool Function(List<String> responses) validate;

  const LoopbackKbRound({
    required this.name,
    required this.instruction,
    required this.prompts,
    required this.validate,
  });
}

class LoopbackSshServer {
  LoopbackSshServer._(this._serverSocket, this.hostKey) {
    _serverSocket.listen(_handleIncomingSocket);
  }

  final ServerSocket _serverSocket;

  /// Active host key presented during KEX; tests can replace this between
  /// connections to simulate server host key rotation.
  OpenSSHEd25519KeyPair hostKey;

  /// When true, accepts TCP connections and silently discards bytes without
  /// ever sending SSH version strings or packets.
  bool silentAfterTcpAccept = false;

  /// When true, drops the socket cleanly during KEX/auth before any channel open.
  bool dropBeforeAuthCompletes = false;

  /// When true, drops the socket on `SSH_MSG_CHANNEL_OPEN` without sending
  /// `SSH_MSG_CHANNEL_CONFIRMATION` (simulating lost channel/exec ack).
  bool dropOnChannelOpenWithoutAck = false;

  /// When true, drops the socket upon receiving `exec` without sending
  /// `SSH_MSG_CHANNEL_SUCCESS` (simulating lost exec ack after dispatch).
  bool dropOnExecWithoutAck = false;

  /// When true, sends `SSH_MSG_CHANNEL_SUCCESS` for `exec`, then destroys the
  /// socket before exit-status/EOF (disconnect after dispatch).
  bool dropAfterExecDispatch = false;

  /// Optional artificial delay after client responds to a keyboard-interactive
  /// round before server replies with next challenge or USERAUTH_SUCCESS.
  Duration serverReplyDelay = Duration.zero;

  /// Optional per-round delay/callback invoked after client responses arrive.
  Future<void> Function(int roundIndex)? onBeforeRoundReply;

  String expectedUsername = 'root';
  bool allowPassword = true;
  String expectedPassword = 'password';
  List<LoopbackKbRound> keyboardInteractiveRounds = const [];
  String shellWelcome = 'OpenWrt Loopback\r\n';
  String Function(String command) onExec = (cmd) => 'root\n';

  int acceptedCount = 0;
  int closedSocketCount = 0;
  final List<List<String>> recordedChallengeResponses = [];
  final List<String> recordedCommands = [];
  final List<Socket> _sockets = [];
  final Completer<void> firstSocketClosed = Completer<void>();

  int get port => _serverSocket.port;

  static Future<LoopbackSshServer> start({
    required OpenSSHEd25519KeyPair hostKey,
  }) async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    return LoopbackSshServer._(socket, hostKey);
  }

  void _handleIncomingSocket(Socket socket) {
    acceptedCount++;
    _sockets.add(socket);
    // Prevent client socket.destroy() TCP RSTs from surfacing as unhandled
    // zone errors on IOSink.done inside the ServerSocket accept zone.
    unawaited(socket.done.catchError((_) {}));

    if (silentAfterTcpAccept) {
      var reported = false;
      void report() {
        if (reported) return;
        reported = true;
        _recordClosed();
      }

      socket.listen(
        (_) {},
        onDone: report,
        onError: (_) => report(),
        cancelOnError: true,
      );
      return;
    }

    _LoopbackConnection(this, socket).start();
  }

  void _recordClosed() {
    closedSocketCount++;
    if (!firstSocketClosed.isCompleted) {
      firstSocketClosed.complete();
    }
  }

  Future<void> close() async {
    for (final s in List<Socket>.from(_sockets)) {
      try {
        s.destroy();
      } catch (_) {}
    }
    _sockets.clear();
    await _serverSocket.close();
  }
}

class _LoopbackConnection {
  _LoopbackConnection(this.server, this.socket);

  static const _serverVersion = 'SSH-2.0-LoopbackTest_1.0';

  final LoopbackSshServer server;
  final Socket socket;

  final ChunkBuffer _rawBuffer = ChunkBuffer();
  final ChunkBuffer _decryptBuffer = ChunkBuffer();
  final SSHPacketSN _sendSN = SSHPacketSN.fromZero();
  final SSHPacketSN _recvSN = SSHPacketSN.fromZero();

  String? _clientVersion;
  Uint8List? _clientKexInit;
  Uint8List? _serverKexInit;
  Uint8List? _sessionId;

  Uint8List Function(Uint8List data)? _encryptFn;
  Uint8List Function(Uint8List block)? _decryptBlockFn;
  Uint8List Function(Uint8List data)? _decryptFullFn;
  Uint8List Function(int sn, Uint8List pkt)? _localMacFn;
  Uint8List Function(int sn, Uint8List pkt)? _remoteMacFn;
  Uint8List Function(Uint8List block)? _pendingDecryptBlockFn;
  Uint8List Function(Uint8List data)? _pendingDecryptFullFn;
  Uint8List Function(int sn, Uint8List pkt)? _pendingRemoteMacFn;
  int _blockSize = 16;
  int _macSize = 32;

  bool _processing = false;
  bool _closed = false;

  int _kbRoundIndex = 0;
  int _nextServerChannelId = 10;
  final Map<int, int> _serverToClientChannels = <int, int>{};
  int? _clientChannelId;

  void start() {
    try {
      socket.add(latin1.encode('$_serverVersion\r\n'));
    } catch (_) {
      _close();
      return;
    }
    socket.listen(
      (chunk) {
        _rawBuffer.add(chunk);
        unawaited(_drain());
      },
      onError: (_) => _close(),
      onDone: _close,
    );
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    server._recordClosed();
    try {
      socket.destroy();
    } catch (_) {}
  }

  void _sendPacket(Uint8List payload) {
    if (_closed) return;
    final align = _encryptFn == null
        ? SSHPacket.minAlign
        : max(SSHPacket.minAlign, _blockSize);
    final packet = SSHPacket.pack(payload, align: align);
    try {
      if (_encryptFn == null) {
        socket.add(packet);
      } else {
        final encrypted = _encryptFn!(packet);
        final tag = _localMacFn!(_sendSN.value, packet);
        final out = BytesBuilder(copy: false)
          ..add(encrypted)
          ..add(tag);
        socket.add(out.takeBytes());
      }
      _sendSN.increase();
    } catch (_) {
      _close();
    }
  }

  Future<void> _drain() async {
    if (_processing || _closed) return;
    _processing = true;
    try {
      while (!_closed && _rawBuffer.isNotEmpty) {
        if (_clientVersion == null) {
          final text = utf8.decode(_rawBuffer.data, allowMalformed: true);
          final nl = text.indexOf('\n');
          if (nl == -1) break;
          final rawLine = _rawBuffer.consume(nl + 1);
          _clientVersion = latin1.decode(rawLine).trim();
          final serverKexMsg = SSH_Message_KexInit(
            kexAlgorithms: [SSHKexType.x25519Rfc.name, SSHKexType.x25519.name],
            serverHostKeyAlgorithms: [SSHHostkeyType.ed25519.name],
            encryptionClientToServer: [SSHCipherType.aes128ctr.name],
            encryptionServerToClient: [SSHCipherType.aes128ctr.name],
            macClientToServer: [SSHMacType.hmacSha256.name],
            macServerToClient: [SSHMacType.hmacSha256.name],
            compressionClientToServer: const ['none'],
            compressionServerToClient: const ['none'],
            firstKexPacketFollows: false,
          );
          _serverKexInit = serverKexMsg.encode();
          _sendPacket(_serverKexInit!);
          continue;
        }

        final payload = _consumePacket();
        if (payload == null) break;
        await _handleMessage(payload);
        _recvSN.increase();
      }
    } catch (_) {
      _close();
    } finally {
      _processing = false;
    }
  }

  Uint8List? _consumePacket() {
    if (_decryptFullFn == null) {
      if (_rawBuffer.length < 4) return null;
      final packetLength = SSHPacket.readPacketLength(_rawBuffer.data);
      if (_rawBuffer.length < 4 + packetLength) return null;
      final packet = _rawBuffer.consumeView(4 + packetLength);
      final paddingLength = SSHPacket.readPaddingLength(packet);
      return Uint8List.sublistView(packet, 5, packet.length - paddingLength);
    }

    final blockSize = _blockSize;
    final macSize = _macSize;
    if (_decryptBuffer.isEmpty) {
      if (_rawBuffer.length < blockSize) return null;
      _decryptBuffer.add(_decryptBlockFn!(_rawBuffer.consumeView(blockSize)));
    }
    final packetLength = SSHPacket.readPacketLength(_decryptBuffer.data);
    final encryptedPacketLength = 4 + packetLength;
    if (_rawBuffer.length + _decryptBuffer.length <
        encryptedPacketLength + macSize) {
      return null;
    }
    final remaining = encryptedPacketLength - _decryptBuffer.length;
    if (remaining > 0) {
      _decryptBuffer.add(_decryptFullFn!(_rawBuffer.consumeView(remaining)));
    }
    final packet = _decryptBuffer.consumeView(encryptedPacketLength);
    final macBytes = _rawBuffer.consumeView(macSize);
    final expectedMac = _remoteMacFn!(_recvSN.value, packet);
    for (var i = 0; i < macSize; i++) {
      if (macBytes[i] != expectedMac[i]) {
        throw StateError('MAC mismatch');
      }
    }
    final paddingLength = SSHPacket.readPaddingLength(packet);
    return Uint8List.sublistView(packet, 5, packet.length - paddingLength);
  }

  Future<void> _handleMessage(Uint8List payload) async {
    final msgId = SSHMessage.readMessageId(payload);
    switch (msgId) {
      case SSH_Message_KexInit.messageId:
        _clientKexInit = Uint8List.fromList(payload);
        break;
      case SSH_Message_KexECDH_Init.messageId:
        final init = SSH_Message_KexECDH_Init.decode(payload);
        final kex = SSHKexX25519();
        final sharedSecret = kex.computeSecret(init.ecdhPublicKey);
        final hostPubBytes = server.hostKey.toPublicKey().encode();
        final exchangeHash = SSHKexUtils.computeExchangeHash(
          digest: SSHKexType.x25519.createDigest(),
          clientVersion: _clientVersion!,
          serverVersion: _serverVersion,
          clientKexInit: _clientKexInit!,
          serverKexInit: _serverKexInit!,
          hostKey: hostPubBytes,
          clientPublicKey: init.ecdhPublicKey,
          serverPublicKey: kex.publicKey,
          sharedSecret: sharedSecret,
        );
        _sessionId ??= exchangeHash;
        final signature = server.hostKey.sign(exchangeHash).encode();
        _sendPacket(
          SSH_Message_KexECDH_Reply(
            hostPublicKey: hostPubBytes,
            ecdhPublicKey: kex.publicKey,
            signature: signature,
          ).encode(),
        );
        _sendPacket(SSH_Message_NewKeys().encode());

        Uint8List derive(SSHDeriveKeyType type, int size) =>
            SSHKexUtils.deriveKey(
              digest: SSHKexType.x25519.createDigest(),
              sharedSecret: sharedSecret,
              exchangeHash: exchangeHash,
              keyType: type,
              sessionId: _sessionId!,
              keySize: size,
            );

        const cipherType = SSHCipherType.aes128ctr;
        const macType = SSHMacType.hmacSha256;
        final encCipher = cipherType.createCipher(
          derive(SSHDeriveKeyType.serverKey, cipherType.keySize),
          derive(SSHDeriveKeyType.serverIV, cipherType.ivSize),
          forEncryption: true,
        );
        final sendMac = macType.createMac(
          derive(SSHDeriveKeyType.serverMacKey, macType.keySize),
        );
        final decCipher = cipherType.createCipher(
          derive(SSHDeriveKeyType.clientKey, cipherType.keySize),
          derive(SSHDeriveKeyType.clientIV, cipherType.ivSize),
          forEncryption: false,
        );
        final recvMac = macType.createMac(
          derive(SSHDeriveKeyType.clientMacKey, macType.keySize),
        );
        _blockSize = decCipher.blockSize;
        _macSize = recvMac.macSize;
        _encryptFn = encCipher.processAll;
        _localMacFn = (sn, pkt) {
          sendMac.updateAll(sn.toUint32());
          sendMac.updateAll(pkt);
          return sendMac.finish();
        };
        // Defer client-to-server decryption until client's SSH_MSG_NEWKEYS arrives.
        _pendingDecryptBlockFn = decCipher.process;
        _pendingDecryptFullFn = decCipher.processAll;
        _pendingRemoteMacFn = (sn, pkt) {
          recvMac.updateAll(sn.toUint32());
          recvMac.updateAll(pkt);
          return recvMac.finish();
        };
        break;
      case SSH_Message_NewKeys.messageId:
        _decryptBlockFn = _pendingDecryptBlockFn;
        _decryptFullFn = _pendingDecryptFullFn;
        _remoteMacFn = _pendingRemoteMacFn;
        _pendingDecryptBlockFn = null;
        _pendingDecryptFullFn = null;
        _pendingRemoteMacFn = null;
        break;
      case SSH_Message_Service_Request.messageId:
        final req = SSH_Message_Service_Request.decode(payload);
        _sendPacket(SSH_Message_Service_Accept(req.serviceName).encode());
        break;
      case SSH_Message_Userauth_Request.messageId:
        await _handleUserauthRequest(
          SSH_Message_Userauth_Request.decode(payload),
        );
        break;
      case SSH_Message_Userauth_InfoResponse.messageId:
        final resp = SSH_Message_Userauth_InfoResponse.decode(payload);
        server.recordedChallengeResponses.add(resp.responses);
        await _handleKbResponse(resp.responses);
        break;
      case SSH_Message_Channel_Open.messageId:
        if (server.dropOnChannelOpenWithoutAck) {
          _close();
          break;
        }
        final open = SSH_Message_Channel_Open.decode(payload);
        _clientChannelId = open.senderChannel;
        final serverChannel = _nextServerChannelId++;
        _serverToClientChannels[serverChannel] = open.senderChannel;
        _sendPacket(
          SSH_Message_Channel_Confirmation(
            recipientChannel: open.senderChannel,
            senderChannel: serverChannel,
            initialWindowSize: 1024 * 1024,
            maximumPacketSize: 32768,
            data: Uint8List(0),
          ).encode(),
        );
        break;
      case SSH_Message_Channel_Request.messageId:
        final req = SSH_Message_Channel_Request.decode(payload);
        final targetChannel =
            _serverToClientChannels[req.recipientChannel] ??
            _clientChannelId ??
            req.recipientChannel;
        if (req.requestType == SSHChannelRequestType.exec) {
          final cmd = req.command ?? '';
          server.recordedCommands.add(cmd);
          if (server.dropOnExecWithoutAck) {
            _close();
            break;
          }
          if (req.wantReply) {
            _sendPacket(
              SSH_Message_Channel_Success(
                recipientChannel: targetChannel,
              ).encode(),
            );
          }
          if (server.dropAfterExecDispatch) {
            _close();
            break;
          }
          final out = utf8.encode(server.onExec(cmd));
          if (out.isNotEmpty) {
            _sendPacket(
              SSH_Message_Channel_Data(
                recipientChannel: targetChannel,
                data: Uint8List.fromList(out),
              ).encode(),
            );
          }
          _sendPacket(
            SSH_Message_Channel_Request.exitStatus(
              recipientChannel: targetChannel,
              exitStatus: 0,
            ).encode(),
          );
          _sendPacket(
            SSH_Message_Channel_EOF(recipientChannel: targetChannel).encode(),
          );
          _sendPacket(
            SSH_Message_Channel_Close(recipientChannel: targetChannel).encode(),
          );
        } else if (req.requestType == SSHChannelRequestType.shell) {
          if (req.wantReply) {
            _sendPacket(
              SSH_Message_Channel_Success(
                recipientChannel: targetChannel,
              ).encode(),
            );
          }
          final welcome = utf8.encode(server.shellWelcome);
          if (welcome.isNotEmpty) {
            _sendPacket(
              SSH_Message_Channel_Data(
                recipientChannel: targetChannel,
                data: Uint8List.fromList(welcome),
              ).encode(),
            );
          }
        } else if (req.wantReply) {
          _sendPacket(
            SSH_Message_Channel_Success(
              recipientChannel: targetChannel,
            ).encode(),
          );
        }
        break;
      case SSH_Message_Channel_Close.messageId:
        final closeMsg = SSH_Message_Channel_Close.decode(payload);
        _serverToClientChannels.remove(closeMsg.recipientChannel);
        break;
      case 80: // SSH_MSG_GLOBAL_REQUEST (RFC 4254 keepalive)
        if (payload.length >= 5) {
          final nameLen = ByteData.sublistView(payload, 1, 5).getUint32(0);
          final wantReplyOffset = 5 + nameLen;
          if (wantReplyOffset < payload.length &&
              payload[wantReplyOffset] != 0) {
            _sendPacket(
              Uint8List.fromList(const [82]),
            ); // SSH_MSG_REQUEST_FAILURE
          }
        }
        break;
      default:
        break;
    }
  }

  List<String> _advertisedMethods() => [
    if (server.allowPassword) 'password',
    if (server.keyboardInteractiveRounds.isNotEmpty) 'keyboard-interactive',
  ];

  Future<void> _handleUserauthRequest(SSH_Message_Userauth_Request req) async {
    if (server.dropBeforeAuthCompletes) {
      _close();
      return;
    }
    if (req.user != server.expectedUsername) {
      _sendPacket(
        SSH_Message_Userauth_Failure(
          methodsLeft: _advertisedMethods(),
        ).encode(),
      );
      return;
    }

    switch (req.methodName) {
      case 'password':
        if (server.allowPassword && req.password == server.expectedPassword) {
          _sendPacket(SSH_Message_Userauth_Success().encode());
        } else {
          _sendPacket(
            SSH_Message_Userauth_Failure(
              methodsLeft: _advertisedMethods(),
            ).encode(),
          );
        }
        break;
      case 'keyboard-interactive':
        if (server.keyboardInteractiveRounds.isEmpty) {
          _sendPacket(
            SSH_Message_Userauth_Failure(
              methodsLeft: _advertisedMethods(),
            ).encode(),
          );
          return;
        }
        _kbRoundIndex = 0;
        await _sendCurrentKbRound();
        break;
      default:
        _sendPacket(
          SSH_Message_Userauth_Failure(
            methodsLeft: _advertisedMethods(),
          ).encode(),
        );
        break;
    }
  }

  Future<void> _sendCurrentKbRound() async {
    if (_closed) return;
    final round = server.keyboardInteractiveRounds[_kbRoundIndex];
    _sendPacket(
      SSH_Message_Userauth_InfoRequest(
        name: round.name,
        instruction: round.instruction,
        lang: '',
        prompts: round.prompts,
      ).encode(),
    );
  }

  Future<void> _handleKbResponse(List<String> responses) async {
    final completedRound = _kbRoundIndex;
    final round = server.keyboardInteractiveRounds[completedRound];
    if (server.serverReplyDelay > Duration.zero) {
      await Future<void>.delayed(server.serverReplyDelay);
    }
    if (server.onBeforeRoundReply != null) {
      await server.onBeforeRoundReply!(completedRound);
    }
    if (_closed) return;

    if (!round.validate(responses)) {
      _sendPacket(
        SSH_Message_Userauth_Failure(
          methodsLeft: _advertisedMethods(),
        ).encode(),
      );
      return;
    }

    _kbRoundIndex++;
    if (_kbRoundIndex < server.keyboardInteractiveRounds.length) {
      await _sendCurrentKbRound();
    } else {
      _sendPacket(SSH_Message_Userauth_Success().encode());
    }
  }
}
