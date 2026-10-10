import io
import os
import json
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
import ai_settings
import ai_service
from errors import UserError
import test_requirements

class AISettingsTests(unittest.TestCase):
    def test_private_settings_redact_key_preserve_on_blank_and_support_protocols(self):
        with tempfile.TemporaryDirectory() as folder:
            app = SimpleNamespace(DB_PATH=Path(folder)/'db.sqlite3')
            result=ai_settings.save(app, {'base_url':'https://example.com/v1','protocol':'openai','model':'model-x','api_key':'private-test-key'})
            self.assertNotIn('api_key',result); self.assertTrue(result['has_key'])
            # Windows 使用 ACL，stat 的权限位不表达 POSIX 的 0600。
            if os.name != 'nt':
                self.assertEqual(ai_settings.config_path(app).stat().st_mode & 0o777,0o600)
            ai_settings.save(app, {'model':'model-y','api_key':''})
            self.assertEqual(ai_settings.load(app)['api_key'],'private-test-key')
            self.assertEqual(ai_settings.endpoint(ai_settings.load(app)),'https://example.com/v1/chat/completions')
            ai_settings.save(app, {'base_url':'https://other.example/v1','api_key':''})
            self.assertFalse(ai_settings.public(app)['has_key'])
            with self.assertRaises(UserError):ai_settings.save(app, {'base_url':'http://remote.example'})

    def test_openai_transport_uses_configured_model_and_validates_response(self):
        captured={}
        def transport(request,timeout):
            captured.update(url=request.full_url,body=json.loads(request.data))
            return io.BytesIO(b'{"choices":[{"message":{"content":"OK"}}]}')
        config={'protocol':'openai','base_url':'http://localhost:8080/v1','model':'local-model','api_key':'test'}
        self.assertEqual(ai_service.complete(config,'system','user',transport),'OK')
        self.assertEqual(captured['body']['model'],'local-model')
        self.assertEqual(captured['url'],'http://localhost:8080/v1/chat/completions')

    def test_thinking_mode_defaults_migrates_and_persists(self):
        with tempfile.TemporaryDirectory() as folder:
            app = SimpleNamespace(DB_PATH=Path(folder)/'db.sqlite3')
            self.assertEqual(ai_settings.load(app)['thinking_mode'], 'disabled')
            ai_settings.config_path(app).write_text(json.dumps({'protocol':'anthropic', 'base_url':'https://example.com', 'model':'model', 'api_key':'test'}))
            self.assertEqual(ai_settings.public(app)['thinking_mode'], 'disabled')
            ai_settings.save(app, {'thinking_mode':'low'})
            self.assertEqual(ai_settings.load(app)['thinking_mode'], 'low')
            ai_settings.save(app, {'model':'other'})
            self.assertEqual(ai_settings.public(app)['thinking_mode'], 'low')
            with self.assertRaises(UserError):
                ai_settings.save(app, {'thinking_mode':'invalid'})
            self.assertEqual(ai_settings.load(app)['thinking_mode'], 'low')

    def test_thinking_parameters_for_each_protocol_and_model(self):
        for protocol, model, disabled, low in (
            ('anthropic', 'claude-test', {'thinking':{'type':'disabled'}}, {'thinking':{'type':'enabled','budget_tokens':1024}}),
            ('openai', 'gpt-test', {'reasoning_effort':'none'}, {'reasoning_effort':'low'}),
            ('openai', 'deepseek-v4.1-flash', {'thinking':{'type':'disabled'}}, {'thinking':{'type':'enabled'},'reasoning_effort':'low'}),
            ('anthropic', 'deepseek-v4.1-flash', {'thinking':{'type':'disabled'}}, {'thinking':{'type':'enabled'},'reasoning_effort':'low'}),
        ):
            for mode, expected in (('disabled',disabled), ('low',low), ('default',{})):
                with self.subTest(protocol=protocol, model=model, mode=mode):
                    captured={}
                    def transport(request,timeout):
                        captured.update(json.loads(request.data))
                        return io.BytesIO(json.dumps({'content':[{'type':'text','text':'OK'}]} if protocol == 'anthropic' else {'choices':[{'message':{'content':'OK'}}]}).encode())
                    config={'protocol':protocol,'model':model,'base_url':'https://example.com','api_key':'test','thinking_mode':mode}
                    self.assertEqual(ai_service.complete(config,'system','user',transport),'OK')
                    actual={key:captured[key] for key in ('thinking','reasoning_effort') if key in captured}
                    self.assertEqual(actual,expected)
                    self.assertEqual(captured['messages'], [{'role':'user','content':'user'}] if protocol == 'anthropic' else [{'role':'system','content':'system'},{'role':'user','content':'user'}])

    def test_fetch_models_uses_draft_connection_without_saving_or_requiring_model(self):
        with tempfile.TemporaryDirectory() as folder:
            app = SimpleNamespace(DB_PATH=Path(folder)/'db.sqlite3')
            ai_settings.save(app, {'protocol':'anthropic','base_url':'https://example.com/v1/messages','model':'old','api_key':'test-key'})
            saved = ai_settings.config_path(app).read_bytes()
            for protocol in ('anthropic','openai'):
                captured={}
                def transport(request,timeout):
                    captured.update(url=request.full_url,headers=dict(request.header_items()),method=request.get_method())
                    return io.BytesIO(b'{"data":[{"id":"model-b"},{"id":"model-a"},{"id":"model-b"},{"id":null}]}')
                result = ai_service.list_models(app, {'protocol':protocol,'base_url':'https://example.com/v1/chat/completions','model':'','api_key':''},transport)
                self.assertEqual(result,{'models':['model-a','model-b']})
                self.assertEqual(captured['url'],'https://example.com/v1/models')
                self.assertEqual(captured['method'],'GET')
                self.assertEqual(captured['headers']['Authorization'],'Bearer test-key')
                self.assertEqual(ai_settings.config_path(app).read_bytes(),saved)
            with self.assertRaises(UserError):
                ai_service.list_models(app, {'base_url':'https://other.example','api_key':''},transport)

    def test_fetch_models_handles_empty_and_invalid_lists(self):
        with tempfile.TemporaryDirectory() as folder:
            app = SimpleNamespace(DB_PATH=Path(folder)/'db.sqlite3')
            config={'protocol':'openai','base_url':'https://example.com','api_key':'test'}
            for data in ({'data':[]}, {'data':{}}, {}, {'data':[{'id':'bad\nname'}]}):
                with self.subTest(data=data), self.assertRaises(UserError):
                    ai_service.list_models(app,config,lambda *_ ,**kwargs: io.BytesIO(json.dumps(data).encode()))

class AIBranchTests(unittest.TestCase):
    setUp = test_requirements.RequirementTests.setUp
    tearDown = test_requirements.RequirementTests.tearDown
    def test_branch_suggestions_validate_output_and_avoid_collisions_without_creating_refs(self):
        import app
        payload={**self.payload,'title':'文件导出','description':'批量导出'}
        run_result=ai_service.suggest_branch(app,payload,lambda *_:'{"branch_name":"feature/file-export"}')
        self.assertEqual(run_result['branch_name'],'feature/file-export')
        self.assertFalse(app.git(self.repo,'branch','--list','feature/file-export').strip())
        app.git(self.repo,'branch','feature/file-export')
        self.assertEqual(ai_service.suggest_branch(app,payload,lambda *_:'{"branch_name":"feature/file-export"}')['branch_name'],'feature/file-export-2')
        for value in ('feature/../bad','$(touch bad)','fix/中文','dev'):
            with self.assertRaises(UserError):ai_service.suggest_branch(app,payload,lambda *_:json.dumps({'branch_name':value}))
