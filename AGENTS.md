# 仓库约定（给 agent 和人看）

本仓库是**公开**仓库。凡是上传的内容，全世界可见。

## 推送前必做

1. 运行脱敏检查：

   ```powershell
   pwsh tools/check-secrets.ps1
   # 或
   tools\check-secrets.cmd
   ```

2. 结果为 `RESULT: BLOCK` 时，先处理掉 HIGH 项：公网 IP、密码、token、私钥、邮箱
   一律替换成占位符，真实值只保留在本地（`D:\35_Deepseek_Harness\` 等非仓库目录）。
3. 只有 `RESULT: PASS` 才执行 `git push`。

## 脱敏写法

| 原值 | 写成 |
|---|---|
| VPS / 云主机公网 IP | `<VPS_IP>`、`<ECS_PUBLIC_IP>` |
| 内网 IP | `<LAN_IP>` |
| 密码 / token | `<PASSWORD>` |
| 邮箱 | `lvwenbin…@gmail.com` |
| 端口 | `<SSH_PORT>`、`<DSH_PORT>` |

确认某个值可以公开时，写进 `tools/secret-allowlist.txt` 并注明原因，不要改脚本规则。

## 文档约定

- `Operation_instruction.md` 是主文档，章节格式 `# N. 标题`，编号递增，不改旧编号。
- 目录在文件开头（约 1–200 行），是手工维护的：新增章节必须同步补目录条目，
  锚点遵循 GitHub 规则（小写、空格转连字符、去标点、中文保留）。
- 文件保持 **UTF-8 无 BOM + CRLF**，否则一次改动会让整篇 diff 变成全文重写。
- 内容来源于本地文档时，原样保留正文，只替换敏感值。
