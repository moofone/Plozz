P='template.html'; t=open(P).read()
def sub(old,new,n=1):
    global t; c=t.count(old); assert c==n,(c,old[:120]); t=t.replace(old,new)
sub('''const tagNames = ids => ids.map(i => TAG_SHORT[TAGS[i].t] || SHORT[TAGS[i].t] || TAGS[i].t);''',
'''const tagNames = ids => ids.map(i => TAG_SHORT[TAGS[i].t] || SHORT[TAGS[i].t] || TAGS[i].t);
/** A favourite filter's name: the one you typed, or else its tags — "Sports · 4K". (The name rides on the saved list.) */
const autoName = ids => tagNames(ids).join(" · ");
const fName = ids => ids.name || autoName(ids);''')
sub('''  const tn = tagNames(S.tags);
  parts.push(...(tn.length > 3 ? [...tn.slice(0, 2), `+${tn.length - 2}`] : tn));''',
'''  const tn = tagNames(S.tags), sv = S.saved.find(ids => ids.name && sameTags(ids, S.tags));
  if (sv) parts.push(sv.name); else parts.push(...(tn.length > 3 ? [...tn.slice(0, 2), `+${tn.length - 2}`] : tn));''')
sub('''  S.saved.forEach((ids, i) => E.push({key:"q:sv:" + i, t:tagNames(ids).join(" · "),''', '''  S.saved.forEach((ids, i) => E.push({key:"q:sv:" + i, t:fName(ids),''')
sub('''name = tagNames(S.saved[i]).join(" · ");''', '''name = fName(S.saved[i]);''')
sub('''    ...S.saved.map((ids, i) => ({key:"fe:" + i, t:tagNames(ids).join(" · "),''', '''    ...S.saved.map((ids, i) => ({key:"fe:" + i, t:fName(ids),''')
sub('''  // fixed top: the name with what saves it (Delete, Save) at the end of its line; under it, search, alone, for the
  // tags below — so it never reads as the name you're saving.
  const topY = pad + z(52) + z(22), fw = z(520), E = S.fe, sw = textW("Save", 600, fs) + 2*px, dw = textW("Delete", 600, fs) + 2*px;
  if (E.i >= 0) items.push({key:"tg:del", kind:"del", t:"Delete", x:w - pad - sw - gx - dw, y:pad - z(2), w:dw, h:ch, line:-1, fixed:true});
  items.push({key:"tg:save", kind:"save", t:"Save", x:w - pad - sw, y:pad - z(2), w:sw, h:ch, line:-1, fixed:true, pri:1});
  items.push({key:"tg:search", kind:"search", x:pad, y:topY, w:fw, h:ch, line, fixed:true});
  const fixedH = topY + ch + z(18);
  // the sections scroll beneath
  const q = S.tq.trim().toLowerCase();''',
'''  // fixed top: the title with Delete and Save at the end of its line; under it, the filter's name, which you can type.
  // There's no tag search: about 100 tags, in sections, are quicker to scan than to spell. Kids' Channels has no name box.
  const topY = pad + z(52) + z(22), fw = z(620), E = S.fe, sw = textW("Save", 600, fs) + 2*px, dw = textW("Delete", 600, fs) + 2*px;
  if (E.i >= 0) items.push({key:"tg:del", kind:"del", t:"Delete", x:w - pad - sw - gx - dw, y:pad - z(2), w:dw, h:ch, line:-1, fixed:true});
  items.push({key:"tg:save", kind:"save", t:"Save", x:w - pad - sw, y:pad - z(2), w:sw, h:ch, line:E.kids ? 0 : -1, fixed:true, pri:1});
  if (!E.kids) items.push({key:"tg:name", kind:"name", x:pad, y:topY, w:fw, h:ch, line, fixed:true});
  const fixedH = E.kids ? topY : topY + ch + z(18);
  // the sections scroll beneath
  const q = "";''')
sub('''  if (!secs.length) labels.push({t:`No tags match “${S.tq}”`, y:0, h:lab});\n''', '')
sub('''  // The title is the filter's name as it will be saved: its tags.''', '''  // The title says what you're doing; the name is in the box below it.''')
sub('''  const actX = Math.min(...L.items.filter(it => it.line < 0).map(it => it.x));''', '''  const actX = Math.min(...L.items.filter(it => it.fixed && it.kind !== "name").map(it => it.x));''')
sub('''${E.kids ? "Kids' Channels" : T.length ? tagNames(T).join(" · ") : "New Favourite Filter"}</span>`''',
    '''${E.kids ? "Kids' Channels" : E.i >= 0 ? "Edit Favourite Filter" : "New Favourite Filter"}</span>`''')
sub('''    if (it.kind === "search"){
      fixed += `<div class="tchip fld${f}" data-pk="${it.key}" style="${B(it.x, it.y, it.w, it.h)};font-size:${L.fs}px"><span class="ic">${IC.search}</span>`
        + (S.tq ? `<span>${S.tq}</span>` : `<span class="t3">Find a tag</span>`) + `</div>`;''',
'''    if (it.kind === "name"){   // your name in white; left alone, the tags' name in grey (it follows the tags)
      fixed += `<div class="tchip fld${f}" data-pk="${it.key}" style="${B(it.x, it.y, it.w, it.h)};font-size:${L.fs}px"><span class="ic">${IC.pencil}</span>`
        + (E.name ? `<span class="one">${E.name}</span>` : `<span class="t3 one">${T.length ? autoName(T) : "Name"}</span>`) + `</div>`;''')
sub('''  if (k === "Enter"){
    if (cur.kind === "tag") E.tags = E.tags.includes(cur.id) ? E.tags.filter(x => x !== cur.id) : [...E.tags, cur.id];''',
'''  if (k === "Enter"){
    if (cur.kind === "name" && !E.name && E.tags.length) E.name = autoName(E.tags);   // the keyboard opens with the name in it
    if (cur.kind === "tag") E.tags = E.tags.includes(cur.id) ? E.tags.filter(x => x !== cur.id) : [...E.tags, cur.id];''')
sub('''      S.saved[i] = [...E.tags];''', '''      const nm = (E.name || "").trim();
      S.saved[i] = Object.assign([...E.tags], nm && nm !== autoName(E.tags) ? {name:nm} : {});''')
sub('''  return {dup, ok:T.length > 0 && !dup && !(E.i >= 0 && sameTags(S.saved[E.i], T))};''',
'''  const was = E.i >= 0 ? S.saved[E.i] : null, nm = (E.name || "").trim(), same = was && sameTags(was, T) && (nm && nm !== autoName(T) ? nm : "") === (was.name || "");
  return {dup, ok:T.length > 0 && !dup && !same};''')
sub('''S.fe = {i, from, tags:i >= 0 ? [...S.saved[i]] : []};''', '''S.fe = {i, from, tags:i >= 0 ? [...S.saved[i]] : [], name:i >= 0 ? S.saved[i].name || "" : ""};''')
sub('''    && ((S.lp === "tags" && S.pkey === "tg:search") || (S.lp === "lineup" && S.pkey === "ln:search"));
  if (typing){
    const f = S.lp === "tags" ? "tq" : "lq";''',
'''    && ((S.lp === "tags" && S.pkey === "tg:name") || (S.lp === "lineup" && S.pkey === "ln:search"));
  if (typing && S.lp === "tags"){   // the name: typing replaces the grey suggestion; Delete edits it (empty goes back to the tags' name)
    const E = S.fe;
    if (k.length === 1 && /[\\p{L}\\p{N} &+\\/'·.-]/u.test(k)){ e.preventDefault(); E.name = (E.name || "") + k; return render(); }
    if (k === "Backspace" && (E.name || E.tags.length)){ e.preventDefault(); E.name = (E.name || autoName(E.tags)).slice(0, -1); return render(); }
  }
  if (typing && S.lp === "lineup"){
    const f = "lq";''')
sub('''opens about 100 tags — channels must have every tag you pick; Save keeps it, Back discards.''',
    '''opens about 100 tags — channels must have every tag you pick. It's named after its tags unless you type a name in the box under the title. Save keeps it, Back discards.''', 2)
open(P,'w').write(t); print("ok")
