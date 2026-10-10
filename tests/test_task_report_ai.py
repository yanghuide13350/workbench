import io
import json
import unittest
from unittest.mock import patch

import task_report_ai


class AIReportTests(unittest.TestCase):
    def test_model_titles_validates_response_and_sends_only_selected_evidence(self):
        captured = {}
        def transport(request, timeout):
            captured['url'] = request.full_url
            captured['body'] = json.loads(request.data)
            return io.BytesIO(json.dumps({'content': [{'type': 'text', 'text': json.dumps({
                'titles': [{'id': 0, 'title': '【文件管理】分组表单下载与提交限制优化'}]
            }, ensure_ascii=False)}]}).encode())
        with patch.object(task_report_ai, 'provider_config', return_value=('https://example.invalid/v1/messages', 'test-token')):
            titles = task_report_ai.model_titles([{'id': 0, 'commits': [{'subject': '修复下载'}]}], transport)
        self.assertEqual(titles[0], '【文件管理】分组表单下载与提交限制优化')
        self.assertEqual(captured['body']['model'], 'deepseek-v4.1-flash')
        self.assertEqual(captured['url'], 'https://example.invalid/v1/messages')

    def test_refine_changes_only_draft_titles_and_keeps_local_fallback(self):
        report = {'rows': [
            {'cells': ['示例项目 A', '本地标题', '', '', '', '', 'feature/file-export', ''], 'title_source': '同模块提交摘要（请复核）',
             'commits': [{'sha': 'a' * 40, 'subject': '修复下载', 'body': '具体工作', 'source_files': ['src/views/files.vue']}]},
            {'cells': ['示例项目 B', '已登记需求', '', '', '', '', '规则配置', ''], 'title_source': '关联需求', 'commits': []},
        ]}
        def service(items):
            self.assertEqual(len(items), 1)
            self.assertEqual(items[0]['commits'][0]['subject'], '修复下载')
            return {0: '【文件管理】修复分组表单下载'}
        refined = task_report_ai.refine_report(report, service)
        self.assertEqual(refined['rows'][0]['cells'][1], '【文件管理】修复分组表单下载')
        self.assertEqual(refined['rows'][1]['cells'][1], '已登记需求')
        self.assertEqual(refined['ai_status'], 'success')
        fallback = task_report_ai.refine_report({'rows': report['rows']}, lambda _: (_ for _ in ()).throw(task_report_ai.AIReportError('服务不可用')))
        self.assertEqual(fallback['ai_status'], 'fallback')
        self.assertIn('服务不可用', fallback['ai_error'])

    def test_model_rejects_generic_or_missing_titles(self):
        def transport(request, timeout):
            return io.BytesIO(json.dumps({'content': [{'type': 'text', 'text': '{"titles":[{"id":0,"title":"本期工作汇总（9 条提交）"}]}'}]}).encode())
        with patch.object(task_report_ai, 'provider_config', return_value=('https://example.invalid/v1/messages', 'test-token')):
            with self.assertRaises(task_report_ai.AIReportError):
                task_report_ai.model_titles([{'id': 0}], transport)

    def test_malformed_model_values_always_return_local_draft(self):
        invalid = [
            {'titles': [{'id': 0, 'title': value}]} for value in (None, 123, {}, [])
        ] + [{'titles': [None]}, {'titles': [{'id': True, 'title': '错误的编号'}]},
             {'titles': [{'id': 0, 'title': '包含\r换行'}]}, {'titles': []}]
        for answer in invalid:
            with self.subTest(answer=answer):
                def transport(request, timeout):
                    return io.BytesIO(json.dumps({'content': [{'type': 'text', 'text': json.dumps(answer)}]}).encode())
                report = {'rows': [{'cells': ['', '本地草稿', '', '', '', '', 'feature/a', ''],
                                   'title_source': '提交主题草稿',
                                   'commits': [{'sha': 'a'*40, 'subject': '新增列表搜索', 'body': '', 'source_files': ['src/a.js']}]}]}
                with patch.object(task_report_ai, 'provider_config', return_value=('https://example.invalid/v1/messages', 'test-token')):
                    result = task_report_ai.refine_report(report, lambda items: task_report_ai.model_titles(items, transport))
                self.assertEqual(result['ai_status'], 'fallback')
                self.assertEqual(result['rows'][0]['cells'][1], '本地草稿')

    def test_invalid_text_block_is_a_handled_error(self):
        for text in (None, 1, {}, []):
            with self.subTest(text=text), patch.object(task_report_ai, 'provider_config', return_value=('https://example.invalid/v1/messages', 'test-token')):
                def transport(request, timeout):
                    return io.BytesIO(json.dumps({'content': [{'type': 'text', 'text': text}]}).encode())
                with self.assertRaises(task_report_ai.AIReportError):
                    task_report_ai.model_titles([{'id': 0}], transport)


if __name__ == '__main__':
    unittest.main()
