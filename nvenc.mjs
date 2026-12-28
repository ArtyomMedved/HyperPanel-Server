import {spawn} from 'node:child_process'
import {fileURLToPath} from 'node:url'
export function child(name,args,stop){
  const proc=spawn(fileURLToPath(new URL('./rtc/'+name+'.exe',import.meta.url)),args,{windowsHide:true,stdio:['pipe','pipe','pipe']})
  proc.on('error',stop)
  proc.stdin.on('error',stop)
  proc.on('close',stop)
  proc.stderr.on('data',data=>console.error(name,String(data).slice(0,300)))
  return proc
}
export function encode(host,low,stop){
  const bitrate=low?'1800k':'4000k'
  const source=host?['-f','lavfi','-i','ddagrab=framerate=30:draw_mouse=1','-vf','hwdownload,format=bgra,scale='+ (low?'1280':'1600')+':-2:flags=fast_bilinear,format=yuv420p']:
    ['-probesize','32','-analyzeduration','0','-f','bmp_pipe','-framerate','30','-i','pipe:0','-vf','scale=trunc(iw/2)*2:trunc(ih/2)*2,format=yuv420p']
  return child('ffmpeg',['-hide_banner','-loglevel','error','-nostdin',...source,'-an','-c:v','h264_nvenc','-preset','p2','-tune','ull','-profile:v','baseline','-rc','cbr','-b:v',bitrate,'-maxrate',bitrate,'-bufsize',low?'240k':'500k','-bf','0','-g','30','-aud','1','-zerolatency','1','-flush_packets','1','-f','h264','pipe:1'],stop)
}
export async function desktopFeed(res,low,check){
  await check()
  if(res.destroyed)return
  const ff=encode(true,low,()=>res.destroy())
  const guard=setInterval(()=>check().catch(()=>res.destroy()),500)
  res.once('close',()=>{clearInterval(guard);ff.kill()})
  ff.stdout.pipe(res)
}
