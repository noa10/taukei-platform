import {defineConfig} from "vite"

const target=process.env.TAUKEI_API_TARGET??"http://127.0.0.1:3101"
const proxy={"/api":{target,changeOrigin:false}}

export default defineConfig({
  server:{host:"127.0.0.1",port:5173,proxy},
  preview:{host:"127.0.0.1",port:4173,proxy},
  build:{target:"es2022"},
})
