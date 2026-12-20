# ReserveFlow 管理后台（front/admin）

Vue 3 + Vite 7 + Element Plus 2.14 的管理后台，对接 `back/ReserveFlow` 的 REST API。

## 一、三条启动路径

| 场景 | 命令 | 访问 | 说明 |
| --- | --- | --- | --- |
| 开发（热更新） | `npm run dev` | http://localhost:5173 | Vite 代理 `/api` → `127.0.0.1:8080`，无 CORS |
| 预览构建产物 | `npm run build && npm run preview` | http://localhost:4173 | preview 也带同样的代理 |
| 单进程演示 | `npm run build` 后由后端托管 | http://localhost:8080/admin/ | 见 `docs/ARCH-P4.md` §8.3（T12 接入） |

**先启动后端**，否则所有接口都会提示「无法连接后端服务」：

```bash
cd back/ReserveFlow
./rfbuild/reserveflow.exe        # 看到 "ReserveFlow 已启动：http://127.0.0.1:8080/api/v1" 即可
```

演示账号：`admin / Admin@123456`（另有 `student01 / User@123456`、`student02 / Black@123456`，均非管理员，无法进入后台）。

## 二、构建

```bash
npm install        # 首次需联网（约 97 个包 / node_modules 约 120MB）
npm run build      # 产 dist/，约 4 秒、1.7MB
```

产物特性（离线可交付）：

- `vite.config.js` 里 `base: './'` → 产物用 `./assets/...` 相对路径，可挂在任意子路径；
- `dist/index.html` 内**无任何 http(s) 外链**（无 CDN、无外部字体），图标全部来自 `@element-plus/icons-vue` 包内 SVG；
- 路由是 **Hash 模式**（`createWebHashHistory`），深链与刷新不依赖后端 history fallback。

> 注意：`dist/index.html` 里是 `type="module"` 脚本，浏览器禁止 `file://` 加载 ES 模块，
> 所以「双击 index.html」实际打不开，请用 `npm run preview` 或静态服务器（含后端 `/admin` 托管）。

## 三、目录约定

```
src/
├── api/          # 按域拆分，只拼 URL 传参；错误统一由 http.js 拦截器处理
├── components/   # 通用组件（PageHeader / DataTable / StatusTag / FilterBar / JsonEditor ...）
├── constants/    # enums.js（前端枚举镜像）、errorCode.js（需要额外动作的码）、storage.js
├── layouts/      # AdminLayout（侧边栏 + 顶栏 + 内容区）
├── router/       # index.js（路由表）+ guard.js（登录/角色守卫）
├── stores/       # Pinia：auth（登录态）/ dict（资源字典）/ ui（loading、折叠）
├── styles/       # 全局重置与布局变量
├── utils/        # format.js（时间/金额/槽位格式化，只做字符串处理）
└── views/        # 页面
```

两条硬约定：

1. **时间不做时区转换**（`utils/format.js` 的 `formatTime` 只把 `T` 换成空格）。
   后端返回的是本地时间字符串（无时区后缀），用 `new Date()` 解析会被当 UTC，东八区会整体偏移 8 小时。
2. **枚举中文双轨**：能拿后端 label 的（资源 `typeLabel`/`statusLabel`、`meta.*`、预约 `statusLabel`、信用 `reasonLabel`）
   一律用后端；后端不给中文的（押金/违约/规则）才用 `constants/enums.js`。

## 四、当前进度

| 批次 | 内容 | 状态 |
| --- | --- | --- |
| T00 | 后端两个只读接口（`/reservations/{id}/timeline`、`/admin/users`） | 已完成 |
| T01 | 脚手架与构建 | 已完成 |
| T02 | 路由、布局、权限守卫 | 已完成 |
| T03 | HTTP 客户端、字典、auth store | 已完成 |
| T04 | 登录闭环（含 localStorage 恢复） | 已完成 |
| T05 | 字典 store 与通用组件 | 已完成 |
| T06~T09 | 资源页 / 占用轴 / 预约页 / 五个动作 | 已完成 |
| T10 | 规则管理页（JsonEditor + 后端 validate 前置校验） | 已完成 |
| T11 | 用户与信用页 / 系统运维页 | 已完成 |
| T12 | `/admin` 静态托管 + demo-seed + 全量回归 | 已完成 |

## 五、演示数据

```bash
npm run seed      # 造 1 条待审核 + 1 条已锁定 + 1 条候补（已完成示例见历史单 id=239）
```

种子脚本是零依赖 Node 脚本，会打印每个单据的后台地址。重复执行是安全的（同编号/同时段会被后端拒，
脚本按 3005/3020 等错误码识别后跳过）。

## 六、单进程演示（后端托管 /admin）

先 `npm run build`，再重新配置 + 构建后端：

```bash
cd front/admin && npm run build
cd ../../back/ReserveFlow
cmake -S . -B rfbuild && cmake --build rfbuild     # POST_BUILD 会把 dist 拷到 <exe>/admin
./rfbuild/reserveflow.exe
```

然后访问 **http://localhost:8080/admin/**（根路径 `/` 会自动跳到这里；`/debug` 仍可直连）。

> CMake 里用 `if(EXISTS)` 守卫 `copy_directory`：`dist` 不存在时只打印一行 STATUS 并跳过，
> **不会中断构建**（`copy_directory` 与 `copy_if_different` 不同，源目录缺失会直接报错）。
