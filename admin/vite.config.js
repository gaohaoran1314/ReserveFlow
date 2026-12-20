import { defineConfig } from 'vite'
import vue from '@vitejs/plugin-vue'

// 后端地址：与 config/config.json 的 server.port 一致
const API_TARGET = 'http://127.0.0.1:8080'

export default defineConfig({
  // D-P4-1：相对路径产物 —— 既能挂在 /admin/ 下，也能直接 file:// 双击打开
  base: './',
  plugins: [vue()],
  server: {
    port: 5173,
    proxy: {
      '/api': { target: API_TARGET, changeOrigin: true },
    },
  },
  // 让 `npm run preview` 也能联调（dist 本身没有代理）
  preview: {
    port: 4173,
    proxy: {
      '/api': { target: API_TARGET, changeOrigin: true },
    },
  },
  build: {
    outDir: 'dist',
    // Element Plus 全量约 1.2MB，压掉无意义的体积警告
    chunkSizeWarningLimit: 2000,
    sourcemap: false,
  },
})
