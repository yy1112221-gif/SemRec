# 번역할 문장 열쇠 모으기: python3 keys.py <stringsdata 폴더> → [열쇠]
import json,glob,re,sys
H=re.compile('[가-힣]')
def keys(d):
    ks=[]
    for f in sorted(glob.glob(d+'/**/*.stringsdata',recursive=True)):
        for e in json.load(open(f)).get('tables',{}).get('Localizable',[]):
            if H.search(e['key']) and e['key'] not in ks: ks.append(e['key'])
    for f in ['main','Notes','FileJob','Material','Reactions','Report']:
        for m in re.findall(r'(?<![A-Za-z])LF\("((?:[^"\\]|\\.)*)"',open(f+'.swift').read()):
            if H.search(m) and m not in ks: ks.append(m)
    for k in ['나','상대','소리','끄덕임','도리질','갸우뚱','웃음','박수','환호','큰 움직임','옆 보기','얼굴 안 보임']:
        if k not in ks: ks.append(k)
    return ks
if __name__=='__main__':
    for i,k in enumerate(keys(sys.argv[1])): print(i,json.dumps(k,ensure_ascii=False))
