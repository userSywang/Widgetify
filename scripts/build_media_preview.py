#!/usr/bin/env python3
"""Build only a media widget in an isolated native host; never install or publish."""
import argparse,json,plistlib,subprocess,hashlib
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
def run(*args):subprocess.run([str(x) for x in args],check=True)
def main():
 p=argparse.ArgumentParser();p.add_argument('--runtime-repair-test',action='store_true');p.add_argument('--display-recovery-test',action='store_true');p.add_argument('--test-link');p.add_argument('--test-kind',choices=['audio','image','video'],default='audio');p.add_argument('--base-app',type=Path,required=True);p.add_argument('--output',type=Path,required=True);a=p.parse_args()
 app=a.output/'Widgetify 媒体下载预览.app'
 if app.exists():p.error('Use a fresh preview directory')
 a.output.mkdir(parents=True,exist_ok=True);run('ditto',a.base_app,app)
 info=plistlib.loads((app/'Contents/Info.plist').read_bytes());bundle='local.widgetify.stylepreview.media.repairtest' if a.runtime_repair_test else 'local.widgetify.stylepreview.media.v1';info.update(CFBundleIdentifier=bundle,CFBundleName='Widgetify 媒体下载预览',CFBundleDisplayName='Widgetify 媒体下载预览',WidgetifyPrimaryInstancePreview=a.runtime_repair_test,WidgetifyMediaDownloadPreview=True,WidgetifyMediaDownloadEnabled=False,WidgetifyStylePreview=False,WidgetifyIntegrationTest=True,WidgetifyPreviewUseMainScreen=True,WidgetifyInspirationEnabled=True)
 if a.test_link:info.update(WidgetifyMediaTestLink=a.test_link,WidgetifyMediaTestKind=a.test_kind)
 (app/'Contents/Info.plist').write_bytes(plistlib.dumps(info))
 prefs={'userDidAddWidgets':True,'WWant_isGuideShowed':True,'initShortcutHasSet':True,'custom.inspiration.bootstrap.v1':True,'appVersion':info['CFBundleShortVersionString']}
 library=Path.home()/'Library/Containers/local.widgetify.custom/Data/Library'
 source=plistlib.loads((library/'Preferences/local.widgetify.custom.plist').read_bytes())
 for k,v in source.items():
  if k.startswith('WWant_') and any(x in k.lower() for x in ['theme','background','color']):prefs[k]=v
 widget={'id':'d1'*16,'name':'widget_name_shortcuts','brief':'widget_brief_shortcuts','type':{'shortcuts':{}},'needPro':False,'size':[{'medium':{}}],'currentSize':{'medium':{}},'screenID':'preview','screenFrame':[[0,0],[1920,1080]],'winFrame':[[780,540],[344,179.5]],'isFixed':False,'isPined':False}
 if a.runtime_repair_test:
  prefs[widget['id']]=['file:///System/Applications/Calculator.app/','file:///System/Applications/Notes.app/']
 seed={'revision':'display-recovery-compact-v2','preferences':prefs,'layoutData':json.dumps([widget]).encode()}
 (app/'Contents/Resources/StylePreview.plist').write_bytes(plistlib.dumps(seed))
 names=['WidgetContext.swift','WaterPresentation.swift','ShortcutCategories.swift','InspirationPresentation.swift','InspirationHistory.swift','InspirationNotion.swift','InspirationIntegration.swift','MediaDownload.swift'];sources=[ROOT/'src'/x for x in names]
 context=app/'Contents/Frameworks/WidgetifyContext.dylib'
 run('xcrun','swiftc','-target','arm64-apple-macos12.0','-emit-library','-parse-as-library',*(['-D','MEDIA_DOWNLOAD_TEST'] if a.test_link else []),*(['-D','DISPLAY_RECOVERY_TEST'] if (a.display_recovery_test or a.runtime_repair_test) else []),*(['-D','MEDIA_GRID_RECOVERY_TEST'] if a.runtime_repair_test else []),*sources,'-o',context,'-Xlinker','-install_name','-Xlinker','@loader_path/WidgetifyContext.dylib')
 run('xcrun','clang','-arch','arm64','-mmacosx-version-min=12.0','-fobjc-arc','-fblocks','-dynamiclib','-framework','AppKit','-framework','UserNotifications','-framework','CoreGraphics','-framework','QuartzCore',*[ROOT/'src'/n for n in ['Enhancements.m','OriginalFolderBridge.m','ComponentIntegration.m','ComponentSettings.m','ReminderSchedule.m','DirectoryReferences.m']],context,'-o',app/'Contents/Frameworks/WidgetifyEnhancements.dylib','-install_name','@rpath/WidgetifyEnhancements.dylib')
 ent=a.output/'entitlements.plist';ent.write_bytes(plistlib.dumps({'com.apple.security.app-sandbox':True,'com.apple.security.network.client':True,'com.apple.security.files.user-selected.read-write':True,'com.apple.security.files.bookmarks.app-scope':True}))
 run('codesign','--force','--sign','-',app/'Contents/Frameworks/WidgetifyEnhancements.dylib');run('codesign','--force','--sign','-',context);run('codesign','--force','--sign','-','--entitlements',ent,app);run('codesign','--verify','--deep','--strict',app)
 (a.output/'preview-manifest.json').write_text(json.dumps({'app':str(app.resolve()),'bundle':bundle,'isolated':True,'mediaOnly':True,'sources':{str(s.relative_to(ROOT)):hashlib.sha256(s.read_bytes()).hexdigest() for s in sources}},indent=2));print(app)
if __name__=='__main__':main()
