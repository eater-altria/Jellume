import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/files/file_source.dart';
import 'package:jellume/core/files/smb_provider.dart';
import 'package:jellume/core/files/webdav_provider.dart';
import 'package:jellume/core/http_transport.dart';

void main() {
  const host = String.fromEnvironment('FILE_TEST_HOST');
  for (final protocol in FileProtocol.values) {
    test(
      '${protocol.name} guests can only list and read the public fixture',
      () async {
        final scope = RequestScope();
        addTearDown(scope.cancel);
        FileSystemProvider create({required bool guestArea}) {
          final provider = switch (protocol) {
            FileProtocol.smb => SmbProvider(
              FileConnection.smb(
                host: host,
                port: 5445,
                share: guestArea ? '只读访客' : 'Media',
                guest: true,
              ),
            ),
            FileProtocol.webdav => WebDavProvider(
              FileConnection.webDav(
                address: 'http://$host:5268/${guestArea ? 'public' : 'dav'}/',
              ),
            ),
          };
          addTearDown(provider.retire);
          return provider;
        }

        final public = create(guestArea: true);
        await public.testConnection(scope);
        final entries = await public.listDirectory('', scope);
        expect(entries.map((item) => item.name), contains('zero.bin'));
        final file = entries.singleWhere(
          (item) => item.name == '中文 #100% + &.bin',
        );
        expect(await public.readRange(file, 65534, 3, scope), [254, 255, 33]);
        await expectLater(
          create(guestArea: false).testConnection(scope),
          throwsA(
            isA<FileFailure>().having(
              (e) => e.code,
              'code',
              anyOf(FileError.authentication, FileError.permission),
            ),
          ),
        );
        expect(await public.readRange(file, 0, 2, scope), [0, 1]);
      },
      skip: host != '127.0.0.1',
    );
  }
}
