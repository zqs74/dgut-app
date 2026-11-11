// 临时验证脚本：拿真实教务成绩页 HTML 跑一遍解析器。
//
// 用途：接教务之前先在电脑上确认真实结构（layui 表头/数据双表、16 列、
// 页码分页），避免在设备上盲改。
//
// 用法：dart run tool/probe_parse.dart <html 路径>
// ignore_for_file: avoid_print

import 'dart:io';

import 'package:dgut_app/model/score.dart';
import 'package:dgut_app/services/html_table.dart';

void main(List<String> args) {
  final String path = args.isNotEmpty
      ? args.first
      : r'D:\16037\Documents\DSHproject\dgut_app\.probe\scores.html';
  final String html = File(path).readAsStringSync();

  final List<Map<String, String>> rows = HtmlTable.parseAll(html);
  print('parseAll rows: ${rows.length}');
  if (rows.isNotEmpty) {
    print('keys: ${rows.first.keys.toList()}');
  }

  final List<DgutScore> scores = ScoreParser.parse(html);
  print('scores: ${scores.length}');
  for (final DgutScore s in scores.take(5)) {
    print(
      '  ${s.course} | 成绩=${s.score} | 学分=${s.credit} | 绩点=${s.point} '
      '| 考核=${s.examWay} | 性质=${s.nature} | 学期=${s.term}',
    );
  }
  final ScoreSummary sum = ScoreParser.summarize(scores);
  print('count=${sum.count} avg=${sum.average}');
}
