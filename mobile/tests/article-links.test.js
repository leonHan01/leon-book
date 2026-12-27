import test from 'node:test';
import assert from 'node:assert/strict';
import { keepArticleLink } from '../src/article-links.js';

test('only native article anchors opt out of the default URI filter', () => {
  function keep(attrValue, localName = 'a', attrName = 'href') {
    const attr = { attrName, attrValue };
    keepArticleLink({ localName }, attr);
    return Boolean(attr.forceKeepAttr);
  }
  assert.ok(keep('leonbook://open?slug=first'));
  assert.ok(keep('leonbook://article?target=foo&heading=one'));
  assert.ok(!keep('leonbook://open?slug=first', 'img', 'src'));
  assert.ok(!keep('leonbook://open?slug=first', 'a', 'onclick'));
  assert.ok(!keep('leonbook://delete?slug=first'));
  assert.ok(!keep('javascript:alert(1)'));
});
