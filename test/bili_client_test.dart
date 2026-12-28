import 'package:dance_coach/bili/bili_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('从文字里找视频', () {
    test('普通链接', () {
      expect(
        BiliClient.findId(
          'https://www.bilibili.com/video/BV1ZNfwYWEvZ/?spm_id_from=333',
        ),
        'BV1ZNfwYWEvZ',
      );
    });

    test('手机 App 的分享文案（短链）', () {
      expect(
        BiliClient.findId('【让日本观众惊掉下巴的“水之呼吸”！-哔哩哔哩】 https://b23.tv/AbCd123'),
        'https://b23.tv/AbCd123',
      );
    });

    test('只有 BV 号', () {
      expect(BiliClient.findId('BV1xx411c7mD'), 'BV1xx411c7mD');
    });

    test('av 号', () {
      expect(BiliClient.findId('av170001'), 'av170001');
      expect(
        BiliClient.findId('https://www.bilibili.com/video/av170001'),
        'av170001',
      );
    });

    test('不是 B 站链接', () {
      expect(BiliClient.findId('https://example.com/video'), isNull);
      expect(BiliClient.findId('今天学了一支舞'), isNull);
    });

    test('分 P 序号', () {
      expect(
        BiliClient.findPart('https://www.bilibili.com/video/BV17x411w7KC?p=3'),
        3,
      );
      expect(
        BiliClient.findPart(
          'https://www.bilibili.com/video/BV17x411w7KC?spm=1&p=12',
        ),
        12,
      );
      expect(BiliClient.findPart('BV17x411w7KC'), isNull);
    });
  });
}
