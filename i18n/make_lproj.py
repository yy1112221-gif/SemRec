# 번역 파일 만들기: python3 i18n/make_lproj.py <앱 Resources 폴더> <stringsdata 폴더>
import json,os,sys
here=os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0,os.path.dirname(here)); os.chdir(os.path.dirname(here))
from keys import keys
res,data=sys.argv[1:3]
D=json.load(open('i18n/strings.json')); ks=keys(data)
miss=[k for k in ks if k not in D]
for k in miss: print('번역 없음 (한국어로 나옴):',k[:70])
def q(t): return '"'+t.replace('\\n','\n').replace('\\','\\\\').replace('"','\\"').replace('\n','\\n')+'"'
NAME={'ko':'세미나 기록','ja':'セミナー記録','en':'Seminar Recorder'}
MIC={'ja':'面接・面談を記録するとき、自分の声も文字起こしするために使います (オンにしたときだけ)。','en':'Used to transcribe your own voice in interviews and meetings (only when you turn it on).'}
AUD={'ja':'セミナーや授業の音を録音し、文字起こしするために使います。','en':'Used to record and transcribe the sound of seminars and classes.'}
for l in ['ko','ja','en']:
    d=f'{res}/{l}.lproj'; os.makedirs(d,exist_ok=True)
    with open(d+'/InfoPlist.strings','w') as f:
        f.write(f'"CFBundleDisplayName" = "{NAME[l]}";\n')
        if l in MIC: f.write(f'"NSMicrophoneUsageDescription" = "{MIC[l]}";\n"NSAudioCaptureUsageDescription" = "{AUD[l]}";\n')
    with open(d+'/Localizable.strings','w') as f:
        f.write('/* 한국어 문장이 열쇠. 만든 파일이므로 직접 고치지 말고 i18n/strings.json 을 고친다 */\n')
        if l!='ko':
            for k in ks:
                if k in D: f.write(f'{q(k)} = {q(D[k][l])};\n')
print(f'번역: {len(ks)}문장, 빠짐 {len(miss)}')
