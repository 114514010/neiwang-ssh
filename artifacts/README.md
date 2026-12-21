# artifacts — 版本产物目录

每个版本一个子目录，名字就是版本号。想找某个版本的二进制，进对应目录拿，不要拿 `dist/` 里的
（那是临时构建输出，随时会被覆盖）。

```
artifacts/
  v1.0.0/  v1.1.0/  v1.2.0/    每个版本一个目录，不想翻就直接进对应版本
    SHA256SUMS       四个二进制的 sha256，拿这个校验下载到的东西
    build-info.txt   构建时间、Go 版本、编译参数、产物清单、当时的验收结论
```

`.gitignore` 只忽略 `dist/` 这类临时构建输出，`artifacts/` 是要进版本库的，别一起忽略掉。

## 怎么用

```bash
cd artifacts/v1.0.0
sha256sum -c SHA256SUMS      # 校验（缺哪个文件会明确报错）
chmod +x publish-linux-amd64
./publish-linux-amd64 version
```

## 二进制放在哪

二进制体积 3–5 MB，不适合走 git 提交，所以分两处：

- **优先**：仓库的 Releases 页面（同名 tag 与这里的目录一致），直接下。
  已挂资产的版本：**v1.3.0** → `neiwang-ssh-v1.3.0-binaries.zip`（含四个静态二进制 + SHA256SUMS + build-info + README），
  包 sha256 `c8bc952907dc92ac890163e2a8419c210ff42dfe27227947669539e6f40be37e`，解压后 `sha256sum -c SHA256SUMS` 四项应全 OK。
- **兜底**：自己编，`make linux` / `make arm64`，产物落在 `dist/`，与本目录的 `SHA256SUMS` 应逐字节一致（Go 静态构建可复现）。

`SHA256SUMS` 与 `build-info.txt` 本身就是“这个版本长什么样”的凭证：即使二进制没传上来，
拿着版本号和这两份文件，也能量出别人给你的是不是同一份东西。

## 加新版本

```bash
V=v1.1.0
mkdir -p artifacts/$V
make linux && make arm64
(cd dist && sha256sum publish-linux-amd64 publish-linux-arm64 sshdsrv-linux-amd64 sshdsrv-linux-arm64) > artifacts/$V/SHA256SUMS
cp artifacts/v1.0.0/build-info.txt artifacts/$V/build-info.txt   # 然后改里面的版本和时间
git add artifacts/$V && git commit -m "artifacts: $V"
```
