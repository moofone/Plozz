let UID = 0;
const svg = inner => `<svg viewBox="0 0 160 90" preserveAspectRatio="xMidYMid slice" xmlns="http://www.w3.org/2000/svg">${inner}</svg>`;
const lg = (id,stops) => `<linearGradient id="${id}" x1="0" y1="0" x2="0" y2="1">${stops.map(([o,c,a=1]) => `<stop offset="${o}" stop-color="${c}" stop-opacity="${a}"/>`).join("")}</linearGradient>`;
const rg = (id,c,a=1) => `<radialGradient id="${id}"><stop offset="0" stop-color="${c}" stop-opacity="${a}"/><stop offset="1" stop-color="${c}" stop-opacity="0"/></radialGradient>`;
const rnd = seed => { let s = seed >>> 0; return () => (s = (Math.imul(s,1664525) + 1013904223) >>> 0) / 4294967296; };
const f1 = n => n.toFixed(1);
function crowd(r,y0,y1,n){ let d=""; const pal=["#cfd6e4","#ffffff","#e2554f","#4f78e2"]; for(let i=0;i<n;i++) d+=`<circle cx="${f1(r()*160)}" cy="${f1(y0+r()*(y1-y0))}" r="${(.4+r()*.7).toFixed(2)}" fill="${pal[i%4]}"/>`; return d; }
const ART = {
  football(o={}){ const i=++UID, r=rnd(o.seed||11), k1=o.k1||"#f2f2f5", k2=o.k2||"#2f6bff", g1=o.g1||"#3d9c48", g2=o.g2||"#2c7a37";
    let pl=""; for(let n=0;n<12;n++){ const y=46+r()*36, s=.8+(y-40)*.05, x=24+r()*112; pl+=`<rect x="${f1(x)}" y="${f1(y-s*3.2)}" width="${(s*1.3).toFixed(2)}" height="${(s*3.2).toFixed(2)}" rx="${(s*.5).toFixed(2)}" fill="${n%2?k1:k2}"/>`; }
    return svg(`<defs>${lg("s"+i,[[0,"#04070c"],[1,"#151d2b"]])}${lg("p"+i,[[0,g2],[1,g1]])}${rg("l"+i,"#fff4d6",.9)}<clipPath id="c${i}"><polygon points="-40,90 200,90 134,38 26,38"/></clipPath></defs>
    <rect width="160" height="90" fill="url(#s${i})"/><rect y="17" width="160" height="21" fill="#1d2433"/><g opacity=".38">${crowd(r,18,37,150)}</g><rect y="36" width="160" height="3" fill="#0d1118"/>
    <polygon points="-40,90 200,90 134,38 26,38" fill="url(#p${i})"/>
    <g clip-path="url(#c${i})" fill="#000" opacity=".12"><rect y="38" width="160" height="5"/><rect y="48" width="160" height="7"/><rect y="62" width="160" height="10"/><rect y="81" width="160" height="12"/></g>
    <g fill="none" stroke="#fff" stroke-opacity=".6" stroke-width=".5"><polygon points="-16,86 176,86 130,41 30,41"/><line x1="80" y1="41" x2="80" y2="86"/><ellipse cx="80" cy="58" rx="15" ry="5.5"/></g>
    ${pl}<circle cx="${f1(60+r()*40)}" cy="61" r=".9" fill="#fff"/><circle cx="6" cy="0" r="36" fill="url(#l${i})" opacity=".55"/><circle cx="154" cy="0" r="36" fill="url(#l${i})" opacity=".55"/>`); },
  f1(o={}){ const i=++UID, car=o.car||"#e10600";
    return svg(`<defs>${lg("s"+i,[[0,"#141a33"],[.55,"#5b3456"],[1,"#e07a45"]])}${rg("g"+i,"#ffb27a",.85)}</defs>
    ${lg("b"+i,[[0,"#2a1f33",0],[.55,"#14141c"],[1,"#1c3a24"]])}${lg("t"+i,[[0,"#2b5534"],[1,"#356a3e"]])}
    <rect width="160" height="52" fill="url(#s${i})"/><circle cx="118" cy="44" r="40" fill="url(#g${i})" opacity=".75"/>
    <rect y="46" width="160" height="44" fill="url(#t${i})"/><rect y="32" width="160" height="16" fill="url(#b${i})"/>
    <path d="M-10 90 L-10 66 C 40 54, 110 50, 170 46 L170 90 Z" fill="#2a2d34"/>
    <path d="M-10 66 C 40 54, 110 50, 170 46" fill="none" stroke="#f4f4f4" stroke-width="2.4" stroke-dasharray="5 5"/>
    <path d="M-10 66 C 40 54, 110 50, 170 46" fill="none" stroke="#d61f2c" stroke-width="2.4" stroke-dasharray="5 5" stroke-dashoffset="5"/>
    <path d="M-10 86 C 50 78, 110 72, 170 68" fill="none" stroke="#fff" stroke-opacity=".35" stroke-width=".6"/>
    <g stroke="#fff" stroke-opacity=".25" stroke-width=".5"><line x1="20" y1="70" x2="52" y2="69"/><line x1="26" y1="73" x2="54" y2="72"/><line x1="16" y1="67" x2="48" y2="66"/></g>
    <g transform="translate(58 62)"><path d="M0 7 L4 5 L14 4.4 L19 2.6 L22 4.2 L33 4.4 L34 7.6 L0 8.2 Z" fill="${car}"/><rect x="32" y="2" width="3" height="5" fill="#111"/><rect x="-1" y="3.5" width="2" height="4" fill="#111"/><circle cx="6" cy="8.4" r="2.6" fill="#0b0b0d"/><circle cx="28" cy="8.4" r="2.6" fill="#0b0b0d"/><path d="M17 4.4 L19.5 2.9 L22 4.3 Z" fill="#111"/></g>`); },
  cycling(){ const i=++UID; const riders=[[58,74,"#f5d000"],[66,72,"#e8438a"],[73,71,"#2a6fdb"],[80,69.5,"#f5d000"],[92,68,"#16a34a"],[104,66.5,"#ffffff"]];
    return svg(`<defs>${lg("s"+i,[[0,"#6fa6e0"],[1,"#d8ebfa"]])}</defs><rect width="160" height="90" fill="url(#s${i})"/>
    <polygon points="0,52 22,30 36,40 58,18 80,38 102,24 124,36 144,22 160,34 160,90 0,90" fill="#7c93a8"/>
    <polygon points="58,18 52,24 58,22 63,25" fill="#fff" opacity=".9"/><polygon points="144,22 139,27 145,25 149,27" fill="#fff" opacity=".9"/><polygon points="102,24 98,28 103,27 106,28" fill="#fff" opacity=".8"/>
    <polygon points="0,62 30,48 64,56 100,44 140,52 160,48 160,90 0,90" fill="#4d7a4f"/>
    <path d="M-10 90 L46 90 Q86 66 170 60 L170 55 Q80 60 -10 82 Z" fill="#8d9298"/>
    <path d="M-10 86 Q84 62 170 58" stroke="#fff" stroke-width=".5" stroke-dasharray="3 3" fill="none" opacity=".8"/>
    ${riders.map(([x,y,c])=>`<g><circle cx="${x}" cy="${y-5.2}" r="1.1" fill="#222"/><path d="M${x-1.6} ${y-1} L${x} ${y-4.4} L${x+1.8} ${y-1.4} Z" fill="${c}"/><circle cx="${x-2}" cy="${y}" r="1.4" fill="none" stroke="#111" stroke-width=".4"/><circle cx="${x+2}" cy="${y}" r="1.4" fill="none" stroke="#111" stroke-width=".4"/></g>`).join("")}`); },
  studio(o={}){ const i=++UID, h=o.h ?? 300; let heads=""; for(let x=3;x<160;x+=7) heads+=`<circle cx="${x}" cy="${88+(x%3)}" r="4.2"/>`;
    return svg(`<defs>${lg("s"+i,[[0,`hsl(${h},55%,8%)`],[1,`hsl(${h},65%,24%)`]])}${rg("g"+i,`hsl(${h+20},90%,65%)`,.9)}</defs>
    <rect width="160" height="90" fill="url(#s${i})"/><rect x="44" y="14" width="72" height="36" rx="2" fill="hsl(${h+40},85%,60%)" opacity=".3"/>
    <g fill="#fff" opacity=".07"><polygon points="28,0 36,0 70,90 10,90"/><polygon points="78,0 84,0 104,90 60,90"/><polygon points="126,0 134,0 150,90 96,90"/></g>
    <ellipse cx="80" cy="82" rx="74" ry="14" fill="url(#g${i})" opacity=".6"/>
    <circle cx="80" cy="50" r="3.4" fill="#0a0910"/><path d="M73 72 Q73 58 80 56.5 Q87 58 87 72 Z" fill="#0a0910"/><g fill="#07060b">${heads}</g>`); },
  quiz(){ const i=++UID; return svg(`<defs>${lg("s"+i,[[0,"#020a14"],[1,"#0a3e5c"]])}${rg("g"+i,"#37d5ff",.9)}</defs>
    <rect width="160" height="90" fill="url(#s${i})"/><circle cx="80" cy="46" r="42" fill="url(#g${i})" opacity=".38"/>
    <g fill="none" stroke="#6fe3ff" stroke-opacity=".5"><ellipse cx="80" cy="76" rx="64" ry="10" stroke-width=".8"/><ellipse cx="80" cy="76" rx="44" ry="7" stroke-width=".6"/><ellipse cx="80" cy="76" rx="26" ry="4" stroke-width=".5"/></g>
    <g fill="#0b2233" stroke="#6fe3ff" stroke-opacity=".6" stroke-width=".5"><rect x="30" y="58" width="16" height="16" rx="1.5"/><rect x="72" y="56" width="16" height="18" rx="1.5"/><rect x="114" y="58" width="16" height="16" rx="1.5"/></g>
    <g fill="#04121c"><circle cx="38" cy="53" r="2.6"/><circle cx="80" cy="51" r="2.6"/><circle cx="122" cy="53" r="2.6"/></g>`); },
  news(o={}){ const i=++UID, h=o.h ?? 215, acc=o.acc||"#e5383b";
    return svg(`<defs>${lg("s"+i,[[0,`hsl(${h},55%,9%)`],[1,`hsl(${h},60%,25%)`]])}${rg("g"+i,`hsl(${h},90%,60%)`,.8)}</defs>
    <rect width="160" height="90" fill="url(#s${i})"/><circle cx="120" cy="30" r="48" fill="url(#g${i})" opacity=".38"/>
    <g fill="#fff" opacity=".08"><rect x="96" y="12" width="2" height="50"/><rect x="108" y="12" width="2" height="50"/><rect x="120" y="12" width="2" height="50"/><rect x="132" y="12" width="2" height="50"/><rect x="144" y="12" width="2" height="50"/></g>
    <circle cx="62" cy="38" r="7" fill="#0b0e16"/><path d="M46 70 Q46 50 62 48 Q78 50 78 70 Z" fill="#0b0e16"/>
    <rect x="20" y="62" width="120" height="28" fill="#070a12"/><rect x="20" y="62" width="120" height=".8" fill="#fff" opacity=".25"/>
    <rect x="10" y="72" width="94" height="9" fill="#fff" opacity=".94"/><rect x="10" y="72" width="16" height="9" fill="${acc}"/>
    <rect x="30" y="75" width="46" height="1.6" fill="#1a1f2b" opacity=".7"/><rect x="30" y="78" width="30" height="1.2" fill="#1a1f2b" opacity=".45"/>`); },
  home(){ const i=++UID; return svg(`<defs>${lg("s"+i,[[0,"#24160f"],[1,"#4d3020"]])}${rg("l"+i,"#ffb35c",.9)}${lg("w"+i,[[0,"#fff1d2"],[1,"#ffc98a"]])}</defs>
    <rect width="160" height="90" fill="url(#s${i})"/><rect x="96" y="12" width="46" height="44" rx="1" fill="url(#w${i})" opacity=".85"/>
    <g fill="#4d3020"><rect x="118" y="12" width="2" height="44"/><rect x="96" y="33" width="46" height="2"/></g>
    <polygon points="96,56 142,56 160,90 70,90" fill="#ffd9a0" opacity=".12"/><circle cx="30" cy="38" r="34" fill="url(#l${i})" opacity=".55"/>
    <path d="M26 30 L34 30 L37 38 L23 38 Z" fill="#f6c27d"/><rect x="29.4" y="38" width="1.2" height="26" fill="#1b110b"/>
    <path d="M44 66 Q44 56 54 56 L104 56 Q114 56 114 66 L114 78 L44 78 Z" fill="#1b110b"/><rect x="0" y="78" width="160" height="12" fill="#150d08"/>`); },
  movie(){ const i=++UID, r=rnd(5); let b="", w="", x=0;
    while(x<160){ const bw=6+r()*12, bh=14+r()*40; b+=`<rect x="${f1(x)}" y="${f1(70-bh)}" width="${f1(bw)}" height="${f1(bh+20)}"/>`; for(let k=0;k<5;k++) if(r()>.45) w+=`<rect x="${f1(x+1+r()*(bw-3))}" y="${f1(70-bh+2+r()*(bh-4))}" width="1.2" height="1.6"/>`; x+=bw+.6; }
    return svg(`<defs>${lg("s"+i,[[0,"#03121a"],[.6,"#0e3a4a"],[1,"#d07a36"]])}${rg("g"+i,"#ff9a3c",.9)}</defs>
    <rect width="160" height="90" fill="url(#s${i})"/><circle cx="80" cy="92" r="62" fill="url(#g${i})" opacity=".55"/>
    <g fill="#04131b">${b}</g><g fill="#ffb15c" opacity=".8">${w}</g><rect y="74" width="160" height="16" fill="#03090d"/>
    <path d="M84 74 L84 64 Q84 61 86 61 Q88 61 88 64 L88 74 Z" fill="#000"/><circle cx="86" cy="58.6" r="2" fill="#000"/>`); },
  ocean(){ const i=++UID, r=rnd(9); let bub="", fish="";
    for(let n=0;n<18;n++) bub+=`<circle cx="${f1(92+r()*30)}" cy="${f1(8+r()*50)}" r="${(.4+r()*1.1).toFixed(2)}"/>`;
    for(let n=0;n<28;n++){ const x=18+r()*60, y=28+r()*30; fish+=`<path d="M${f1(x)} ${f1(y)} l3 -1 l0 2 Z"/>`; }
    return svg(`<defs>${lg("s"+i,[[0,"#1a6aa0"],[.5,"#0b3a63"],[1,"#03111f"]])}</defs><rect width="160" height="90" fill="url(#s${i})"/>
    <g fill="#bfe8ff" opacity=".09"><polygon points="40,0 52,0 30,90 4,90"/><polygon points="80,0 88,0 86,90 62,90"/><polygon points="118,0 124,0 140,90 116,90"/></g>
    <g fill="#9fd3f2" opacity=".55">${fish}</g><g fill="none" stroke="#d6f1ff" stroke-opacity=".5" stroke-width=".4">${bub}</g>
    <path d="M96 64 q6 -4 14 -2 l8 -3 l-2 4 l2 4 l-8 -3 q-8 2 -14 0 z" fill="#020b14"/><path d="M0 84 Q30 76 60 82 T120 80 T160 82 L160 90 L0 90 Z" fill="#020a12"/>`); },
  savanna(){ const i=++UID; return svg(`<defs>${lg("s"+i,[[0,"#3b1f4a"],[.45,"#d0653a"],[1,"#f6c26b"]])}${rg("g"+i,"#fff0c2",.95)}</defs>
    <rect width="160" height="90" fill="url(#s${i})"/><circle cx="104" cy="58" r="32" fill="url(#g${i})" opacity=".6"/><circle cx="104" cy="58" r="11" fill="#fff3cf"/>
    <path d="M0 66 Q40 60 80 64 T160 62 L160 90 L0 90 Z" fill="#2a160d"/>
    <path d="M42 66 L43.4 46 L44.6 46 L46 66 Z" fill="#2a160d"/><ellipse cx="44" cy="45" rx="20" ry="4" fill="#2a160d"/><ellipse cx="38" cy="42.5" rx="10" ry="2.6" fill="#2a160d"/>
    <g fill="#2a160d"><path d="M120 66 l0 -9 l1 0 l0 9 z M126 66 l0 -9 l1 0 l0 9 z M119.5 57.5 l8 0 l0 -2.5 l-8 0 z M126 55.5 l4 -12 l1.2 .4 l-3.6 12 z"/><ellipse cx="131" cy="42.4" rx="2.2" ry="1.2"/></g>`); },
  drama(o={}){ const i=++UID, warm=o.warm||"#f5d9a6", h=o.h ?? 230;
    return svg(`<defs>${lg("s"+i,[[0,`hsl(${h},40%,6%)`],[1,`hsl(${h},35%,18%)`]])}${rg("g"+i,warm,.8)}</defs>
    <rect width="160" height="90" fill="url(#s${i})"/><circle cx="81" cy="48" r="46" fill="url(#g${i})" opacity=".3"/>
    <rect x="70" y="18" width="22" height="58" fill="${warm}" opacity=".9"/><polygon points="70,76 92,76 120,90 40,90" fill="${warm}" opacity=".22"/>
    <circle cx="81" cy="40" r="3" fill="#05060a"/><path d="M76 76 L76 52 Q76 45 81 45 Q86 45 86 52 L86 76 Z" fill="#05060a"/>`); },
  golf(){ const i=++UID; return svg(`<defs>${lg("s"+i,[[0,"#5d9ee0"],[1,"#cfe6f7"]])}${lg("f"+i,[[0,"#5fae4f"],[1,"#3f8d38"]])}</defs>
    <rect width="160" height="90" fill="url(#s${i})"/><path d="M0 46 Q40 36 80 44 T160 40 L160 90 L0 90 Z" fill="#2f6e3a"/>
    <g fill="#24562e"><ellipse cx="18" cy="42" rx="14" ry="9"/><ellipse cx="146" cy="38" rx="16" ry="10"/><ellipse cx="128" cy="42" rx="10" ry="7"/></g>
    <path d="M-10 90 Q50 56 100 58 Q140 60 170 54 L170 90 Z" fill="url(#f${i})"/><ellipse cx="104" cy="60" rx="14" ry="3" fill="#7cc463"/>
    <rect x="106" y="44" width=".6" height="16" fill="#fff"/><path d="M106.6 44 L113 46 L106.6 48 Z" fill="#ffd400"/>
    <path d="M30 82 Q56 72 66 71" fill="none" stroke="#e9dcb4" stroke-width="3" opacity=".7"/>`); },
  tennis(){ const i=++UID, r=rnd(31); return svg(`<defs>${lg("s"+i,[[0,"#0d1b2e"],[1,"#1b3150"]])}</defs>
    <rect width="160" height="90" fill="url(#s${i})"/><rect y="16" width="160" height="18" fill="#122640"/><g opacity=".3">${crowd(r,17,33,120)}</g>
    <polygon points="-10,90 170,90 128,34 32,34" fill="#2a5aa8"/><polygon points="8,90 152,90 118,38 42,38" fill="#3b78c9"/>
    <g fill="none" stroke="#fff" stroke-opacity=".8" stroke-width=".5"><polygon points="12,88 148,88 116,40 44,40"/><line x1="80" y1="40" x2="80" y2="88"/><line x1="30" y1="62" x2="130" y2="62"/></g>
    <rect x="24" y="59" width="112" height="3" fill="#0b0f16" opacity=".6"/><circle cx="96" cy="48" r="1" fill="#e6ff3a"/>
    <g fill="#f2f2f2"><rect x="56" y="74" width="2.2" height="7" rx="1"/><rect x="98" y="43" width="1.4" height="4" rx=".6"/></g>`); }
};
const art = ch => ART[ch.art[0]](ch.art[1] || {});
