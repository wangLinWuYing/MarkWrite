#!/usr/bin/env python3
"""Use an isolated profile and generated documents. Run with an app bundle or executable path."""
import argparse, os, re, subprocess, tempfile, zipfile
from pathlib import Path
import xml.etree.ElementTree as ET

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("app", nargs="?", type=Path, default=Path("dist/MarkWrite.app"))
parser.add_argument("--headless", action="store_true", help="Run noninteractive checks without an AppKit desktop")
args = parser.parse_args()
app = args.app.resolve()
exe = app / 'Contents/MacOS/MarkWrite' if app.is_dir() else app
work = tempfile.TemporaryDirectory(prefix='mw431-')
tmp = Path(work.name).resolve()
home = tmp / 'home'
(home / 'Library/Application Support').mkdir(parents=True)
temp = tmp / 'temp'
temp.mkdir()
env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), TMPDIR=str(temp) + '/')

def run(*args, ok=True):
    out = subprocess.run([exe, *args], env=env, timeout=85, capture_output=True, text=True)
    if (out.returncode == 0) != ok:
        raise RuntimeError(out.stdout[-1800:] + out.stderr[-1800:])
    return out.stdout, out.stderr

result, _ = run('--selftest')
print(result.strip().splitlines()[-1], flush=True)
root = tmp / '作品'
root.mkdir()
epub = tmp / '测试.epub'

def check(expected, book=root):
    out, warn = run('--export-epub',book,epub)
    assert f'chapters={len(expected)} ' in out and 'truncated' not in out, out
    with zipfile.ZipFile(epub) as z:
        assert z.testzip() is None and z.namelist()[0]=='mimetype'
        assert z.read('mimetype') == b'application/epub+zip'
        assert len(z.namelist())==len(set(z.namelist()))
        for name in z.namelist():
            if name.endswith(('.xhtml','.xml','.opf')):
                ET.fromstring(z.read(name))
        nav = ET.fromstring(z.read('OEBPS/nav.xhtml'))
        links = nav.findall('.//{*}a')
        assert [a.text for a in links] == expected, [a.text for a in links][:6]
        opf = ET.fromstring(z.read('OEBPS/content.opf'))
        mapping = {i.get('id'):i.get('href') for i in opf.findall('.//{*}item')}
        assert all('OEBPS/'+name in z.namelist() for name in mapping.values())
        assert [mapping[i.get('idref')] for i in opf.findall('.//{*}itemref') if i.get('idref') not in ('nav', 'cover')] == [a.get('href') for a in links]
        for a in links:
            assert a.text in z.read('OEBPS/'+a.get('href')).decode()
    return warn

def title(i): return f'第{i}章'
def chapter(d,i):
    (d/f'{title(i)}.md').write_text(f'# {title(i)}\n\n正文 {i}')
for n in range(1,302):
    chapter(root,n)
    if n in (299,300,301):
        assert not check([title(i) for i in range(1,n+1)])
        print(f'✓ 单目录 {n} 章，逐章校验目录、正文、阅读顺序')
(root/'第301章.md').unlink()
vol = root/'续卷'
vol.mkdir()
for i in range(301,306): chapter(vol,i)
expected=[title(i) for i in range(1,306)]
assert not check(expected)
print('✓ 根目录 300 章 + 子目录 5 章，逐章核对 305 章')
for i in range(1,301):
    d=root/('卷1' if i<=150 else '卷2')
    d.mkdir(exist_ok=True)
    (root/f'{title(i)}.md').rename(d/f'{title(i)}.md')
assert not check(expected)
print('✓ 分卷 150 + 150 + 5 章')
d=tmp/'文稿'
d.mkdir()
(d/'1.md').write_text('# 开篇\n\n[后记](2.md)\n\n![图](missing.png)')
(d/'2.md').write_text('# 后记\n\n完。', encoding='utf-16')
(d/'人物设定.txt').write_text('不要导出')
(d/'创作笔记').mkdir()
(d/'创作笔记/便签.md').write_text('秘密')
(d/'空白.md').write_text('\n ')
(d/'损坏.md').write_bytes(bytes(range(32))*20)
(d/'循环').symlink_to(d, target_is_directory=True)
warn=check(['开篇','后记'],d)
for problem in ('人物设定.txt','创作笔记/便签.md','空白.md','损坏.md','循环','missing.png'):
    assert problem in warn, (problem,warn)
with zipfile.ZipFile(epub) as z:
    assert b'href="chap-002.xhtml"' in z.read('OEBPS/text/chap-001.xhtml')
    assert '不要导出'.encode() not in epub.read_bytes()
print('✓ 参考资料、空白、异常编码、目录环、缺图提示、跨章链接、UTF-16')
before=epub.read_bytes()
empty=tmp/'empty'
empty.mkdir()
run('--export-epub',empty,epub,ok=False)
assert epub.read_bytes()==before
print('✓ 导出失败不覆盖原书',flush=True)
if args.headless:
    work.cleanup()
    print("无界面回归通过。请在 Mac 桌面上运行 make test 验证窗口、Word 和 PDF。")
    raise SystemExit(0)

sample=tmp/'sample'
sample.mkdir()
doc=sample/'测试文稿.md'
doc.write_text('# 海边来信\n\n'+''.join(f'## 第{i}节 潮声\n\n'+'傍晚，渡船离开了小岛。\n\n'*6 for i in range(1,24)))
out,err=run('--apptest','--load',doc)
print(out,err)
assert 'APPTEST RESULT: OK' in out and 'outlineCount=24' in out
assert not re.search(r'reentrant operation|runtime issue|Publishing changes|Modifying state|assertion failure',err,re.I),err
print('✓ 应用窗口回归通过')
work.cleanup()
