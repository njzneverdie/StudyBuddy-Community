import {getStore} from '@netlify/blobs'
import {directory} from '../directory.mjs'
import {createWidgetSender} from '../widget-apns.mjs'
const send = createWidgetSender()
export default function rooms(request,context) {
  return directory(request, getStore({name:'classrooms-v1',consistency:'strong'}), fetch, Date.now,
    {send, waitUntil:task=>context.waitUntil(task)})
}
export const config = {
  path:['/v1/directory','/v1/classroom'],
  rateLimit:{windowSize:60, windowLimit:1200, aggregateBy:['ip','domain']}
}
