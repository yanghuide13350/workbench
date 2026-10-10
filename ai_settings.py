"""User-private AI settings beside the desktop database, never a bundled asset."""
import json
import os
import tempfile
from pathlib import Path
from urllib.parse import urlsplit
from errors import UserError

DEFAULT_MODEL = 'deepseek-v4.1-flash'

def config_path(app):
    return Path(app.DB_PATH).parent / 'ai-settings.json'

def load(app):
    path = config_path(app)
    if not path.exists():
        return {'protocol': 'anthropic', 'base_url': '', 'model': DEFAULT_MODEL, 'api_key': '', 'thinking_mode': 'disabled'}
    try:
        value = json.loads(path.read_text())
        if not isinstance(value, dict):
            raise ValueError()
        return {'thinking_mode': 'disabled', **value}
    except (OSError, ValueError) as exc:
        raise UserError('AI 配置读取失败，请重新保存配置') from exc

def public(app):
    config = load(app)
    return {k: config.get(k, '') for k in ('protocol', 'base_url', 'model', 'thinking_mode')} | {'has_key': bool(config.get('api_key'))}

def prepare(app, body):
    old = load(app)
    config = {k: body.get(k, old.get(k, '')) for k in ('protocol', 'base_url', 'model', 'thinking_mode')}
    if any(not isinstance(v, str) for v in config.values()):
        raise UserError('AI 配置格式无效')
    config = {k: v.strip() for k, v in config.items()}
    if config['thinking_mode'] not in ('disabled', 'low', 'default'):
        raise UserError('请选择有效的思考模式')
    parsed = urlsplit(config['base_url'])
    if config['protocol'] not in ('anthropic', 'openai') or not parsed.hostname or parsed.username or parsed.password or parsed.query or parsed.fragment:
        raise UserError('请填写有效的 AI 协议和接口地址')
    if parsed.scheme != 'https' and not (parsed.scheme == 'http' and parsed.hostname in ('localhost', '127.0.0.1', '::1')):
        raise UserError('AI 接口请使用 HTTPS，本机服务可使用 HTTP')
    if not config['model'] or len(config['model']) > 160 or len(config['base_url']) > 2048:
        raise UserError('请填写有效的接口地址和模型名称')
    key = body.get('api_key', '')
    if not isinstance(key, str) or len(key) > 4096 or '\n' in key or '\r' in key:
        raise UserError('AI 密钥格式无效')
    same_host = urlsplit(old.get('base_url', '')).hostname == parsed.hostname
    config['api_key'] = key.strip() or (old.get('api_key', '') if same_host else '')
    if body.get('clear_key') is True:
        config['api_key'] = ''
    return config

def save(app, body):
    config = prepare(app, body)
    path = config_path(app); path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix='.ai-settings-', dir=path.parent)
    try:
        with os.fdopen(fd, 'w') as file:
            json.dump(config, file, ensure_ascii=False)
        os.chmod(tmp, 0o600); os.replace(tmp, path)
    finally:
        if os.path.exists(tmp): os.unlink(tmp)
    return public(app)

def endpoint(config):
    base = config['base_url'].rstrip('/')
    suffix = '/messages' if config['protocol'] == 'anthropic' else '/chat/completions'
    if base.endswith(suffix): return base
    return base + (suffix if base.endswith('/v1') else '/v1' + suffix)
