// Only preserve native article navigation, never arbitrary automation actions.
export function keepArticleLink(node, attribute) {
  if (node.localName !== 'a' || attribute.attrName !== 'href') return;
  const value = attribute.attrValue;
  if (!/^leonbook:\/\/(open|article)\?/i.test(value) || /[\u0000-\u001f\u007f]/.test(value)) return;
  const url = new URL(value);
  if (url.searchParams.get('slug') || (url.host === 'article' && url.searchParams.get('target'))) {
    attribute.forceKeepAttr = true;
  }
}
