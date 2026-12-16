#ifndef WXKEEP_RUNTIME_H
#define WXKEEP_RUNTIME_H

// ---- 测试缝（仅单测使用；运行时走 runtime.json 配置）----
// 把 data 构造成长串 SSO（内容须为含 <replacemsg>…</replacemsg> 的 XML），
// 执行一次 hook 改写逻辑并把结果留在 data 内，返回内文长度；-1 = 未命中/放弃。
// tip 内可含 {from} 占位符（以原内文首对引号内的昵称展开）。
long wxkeep_runtime_test_rewrite(unsigned char *data, unsigned long data_len,
                                 const char *tip, unsigned long tip_len);
// 对伪 mach_header_64（32B 头 + LC_UUID）执行 270099 身份判定；1 = 匹配。
// len = hdr 起可读字节数——命令区游走以 min(32+sizeofcmds, len) 为界
// （模糊测试实证：只信 sizeofcmds 的裸缓冲契约会冲出未映射页）。
int wxkeep_runtime_test_uuid_match(const void *hdr, unsigned long len);
// 切换自发撤回门（“你撤回…”内文是否也改写；默认 0=不改）。
void wxkeep_runtime_test_set_policy(int rewrite_self);
// 解析 runtime.json 形态的 JSON 字节装载外部 hooks 表（重置旧态），
// 返回被接受的行数（0 = 外部表不启用）；JSON 不可解析返回 -1。
int wxkeep_runtime_test_parse_hooks(const char *json, unsigned long json_len);
// 读取第 idx 行外部表条目的核心字段；越界返回 -1。
int wxkeep_runtime_test_hook_row(int idx, unsigned long *hook_off,
                                 unsigned long *msg_arg, unsigned long *xml_sso_off,
                                 int *is_arm64, int *expected_len);
// 函数级身份门核对缝（77 续）：对伪镜像缓冲（段表 + LC_FUNCTION_STARTS）
// 执行与 install_hook 同一的核对。1=匹配 0=失配 -1=元数据缺失。
// func_size 语义 = 函数起点到下一函数起点的距离（与 machutil 派生同源）。
int wxkeep_runtime_test_func_size_verify(const void *hdr, unsigned long avail,
                                         unsigned long hook_off,
                                         unsigned long func_size);
// 同上：anchor 门核对（anchor_va 为切片内 VM 偏移；bytes ≤64B）。
int wxkeep_runtime_test_anchor_verify(const void *hdr, unsigned long avail,
                                      unsigned long anchor_va,
                                      const unsigned char *bytes, unsigned long len);
// 通用 keeptip 缝：对 XML 缓冲执行 <newmsgid> 数字清零，返回清零个数。
int wxkeep_runtime_test_zero(unsigned char *data, unsigned long len);
// T4 实验缝：对 XML 缓冲执行 <msgid> 数字清零（等长），返回清零个数。
int wxkeep_runtime_test_zero_msgid(unsigned char *data, unsigned long len);
// 按 plist 语义从任意路径加载配置并应用（生产同路径），返回接受的 hooks
// 行数（-1 = 文件不可解析）；应用前重置 tip/策略/hooks。
int wxkeep_runtime_test_load_config_file(const char *path);
// 当前生效文案的字节长度。
int wxkeep_runtime_test_tip_len(void);
// marker 候选目录回落策略缝（77 续）：按序尝试两目录写 runtime.marker，
// 返回首个成功序号（0/1），全败 -1。
int wxkeep_runtime_test_marker_dirs(const char *d1, const char *d2);
// marker 内容缝（123 轮 P2-3）：生产格式串按当前全局构造的一行（静态
// 缓冲）。锁「格式串键名 ↔ CLI 解析键名」双侧一致。
const char *wxkeep_runtime_test_marker_content(void);
// per-arch 串对象头布局缝（77 续⑧）：1=arm64 变体布局（flag=[0x17] 符号
// /data@[0]/size@[8]），0=x64 标准布局（byte0 奇=长/size@[8]/ptr@[0x10]）。
void wxkeep_runtime_test_set_arm64_layout(int arm64);
// 透传契约端到端缝（77 续⑨，仅 arm64 宿主）：MAP_JIT 哨兵函数（8 整型
// 寄存器参 + 1 栈参 + 2 FP 参）经生产蹦床/stub 公共路径挂钩后调用，参数
// 逐位穿透返回 1；失配 0；装挂失败 -1；非 arm64 宿主 -2；哨兵自检失败
// -3；hook 链未到达 -4。锁死「hook 链清参数寄存器」（x6 草稿/FP 参被
// memcpy 清/sp 未复原）——T4 渲染破坏机制的回归防线。
long wxkeep_runtime_test_hook_transparency(void);
// 透传缝的排障出口：diff = 挂钩调用结果 ⊕ 期望的指纹（按位指认被破坏
// 的参数槽）；got = 挂钩调用原样返回值。
long wxkeep_runtime_test_transparency_diff(void);
long wxkeep_runtime_test_transparency_got(void);
// 转储哨兵逐槽出口（调试用）：idx 0..7=x0..x7，8=[sp] 栈参，9=d0，10=d1，
// 11=x30，12=sp；hooked=1 挂钩调用 / 0 基线调用。
long wxkeep_runtime_test_transparency_slot(int idx, int hooked);
// 线程静默写窗诊断（77 续⑩）：上次安装静默的线程数（-1 = task_threads
// 枚举失败，退化为无静默直写）。
int wxkeep_runtime_test_quiesce_count(void);
// SLOT 链回归缝（97 轮，仅 arm64 宿主）：把 T6 生产链路（entry patch
// 形态 + try_slot_fill 生产实参 + 发布序）原样架在哨兵函数上端到端走
// 一遍。返回 1=链路通（hook 逻辑到达且透传逐位）；0=返回值失配；
// -1=蹦床/武装失败；-2=非 arm64 宿主；-3=哨兵自检失败；-4=hook 逻辑
// 未到达（96 轮 fires=0 故障形态：SLOT 指了蹦床本体）；-5/-6=建设失败。
// 锁死「SLOT 语义 = naked thunk」——回退成蹦床即刻红。
long wxkeep_runtime_test_slot_chain(void);

// 自发撤回判别缝（77 续㉘）：1=keep/zero 门放行（非自发 XML）；0=自发
// （「你撤回」命中——原生删除+原生提示，零干预）。T5 F1 修复的判别器锁。
int wxkeep_runtime_test_keep_gate(const unsigned char *xml, unsigned long len);
// 热重载缝（77 续㉘）：按生产热重载应用面（仅策略键，hooks 不动）装载
// 指定路径配置。0=应用成功且 hooks 未动；1=hooks 被触碰（契约破坏）；
// -1=文件不可解析。
int wxkeep_runtime_test_reload_config(const char *path);
// 当前外部 hooks 表行数（热重载契约断言用）。
int wxkeep_runtime_test_ext_hooks_count(void);
// V3-M2 克隆缝：newmsgid 提取（只读孪生）。1=提取到非零值；0=无 tag/全零。
int wxkeep_runtime_test_extract_newmsgid(const unsigned char *data, unsigned long len,
                                         unsigned long long *out);
// V3-M2 克隆缝：捕获入口端到端驱动（提取→深拷贝→派发；快照派发前落盘，
// 返回即可读）。1=捕获成功；0=无 newmsgid（skips 计）。
int wxkeep_runtime_test_clone_capture(const unsigned char *data, unsigned long len,
                                      unsigned long long *msgid,
                                      char *from, unsigned long fromcap);
// V3-M2 克隆缝：证据计数读回（captures/skips/nomethods；任一出口可 NULL）。
void wxkeep_runtime_test_clone_counts(int *captures, int *skips, int *nomethods);
// 124 轮事件池缝：健康计数读回（drops/gaps=两池合计；consumed/ticket 按
// evt/full 池分别回传；任一出口可 NULL）。
void wxkeep_runtime_test_clone_pool_stats(int *drops, int *gaps,
                                          unsigned long long *evt_consumed,
                                          unsigned long long *evt_ticket,
                                          unsigned long long *full_consumed,
                                          unsigned long long *full_ticket);
// V3-M2-R4 写点捕获缝：合成向量（候选 B 形态）直接驱动 clone_hook_body，
// 返回单事件处理结果（1=入池 / 0=跳过 / -1=行拒绝；151 轮 lane3 勘误：
// 旧注释「返回捕获对象数」与实现不符——本缝按事件返回，捕获累计看
// objcaps 出参）。content_bytes = 合成 content 字节数（≤1MB 预算）。
int wxkeep_runtime_test_clone_rows(unsigned long long content_bytes,
                                   int *rows, int *skips, int *objcaps);
// V3-M2-R5 配对缝：配对完整记录数（XML 暂存 → 写点消费）。clear_pending
// 非 0 时先清配对槽（测试隔离）。配对通路测试 = 先 wxkeep_runtime_test_
// clone_capture（真实 XML 捕获暂存 msgid）再 wxkeep_runtime_test_clone_rows。
int wxkeep_runtime_test_clone_pair_count(int clear_pending);
// R6 证据步缝（110 轮）：clsvc 身份门判定本体——合成 consumer（+0xb78 →
// svc，svc+0=vtable 词）经 thunk 同款全局驱动 clone_hook_body；vt_mismatch
// 非 0 时填错 vtable（应不命中）。返回本次 clsvc 命中增量（0/1）。
int wxkeep_runtime_test_clone_svc(int vt_mismatch, int *rows);
// SLOT 落点双门缝（110 轮 P0）：prefill 非 0 = SLOT 预置非零内容——生产
// try_slot_fill 的真零门必须拒装（返回 1）；prefill 0 = 照常武装（返回 0）。
long wxkeep_runtime_test_slot_gate(int prefill);
// R6 接线缝（111 轮）：hooks 行 rd 组字段读回（组不在场返回 -1）。
int wxkeep_runtime_test_hook_row_rd(int idx, unsigned long *lookup_off,
                                    unsigned long *wrap_off, unsigned long *getter_off,
                                    unsigned long *x2single_off, unsigned long *x2desc_off,
                                    unsigned long *x2ctx_off, unsigned long *key_slot,
                                    unsigned long *lookup_fs);
// R6 接线缝：24B 串对象头 → key 字节快照（sso_key_snapshot 直驱；返回长度）。
int wxkeep_runtime_test_sso_key_snapshot(const unsigned char *head24,
                                         char *out, int cap);
// R6 接线缝：注入 thunk 同款帧快照（x19 / caller_sp / key 槽偏移 / 启用位）。
void wxkeep_runtime_test_set_clone_frame(unsigned long long x19,
                                         unsigned long long caller_sp,
                                         unsigned int key_slot_off, int enable);
// R15/R16 接线缝（141 轮）：注入 lookup 直挂全局（lu svc/keyptr/seq——
// 生产由 revoke_lu_hook thunk 写；测试布置 lu 快路形态。svc=0 即复位）。
void wxkeep_runtime_test_set_lu(unsigned long long svc,
                                unsigned long long keyptr,
                                unsigned long long seq);
// dylib 版本自标识读回（141 轮）：返回 "WXKEEP_DYLIB_VERSION=<semver>"
// 串——与 CLI 版本常量的契约锁断言面。
const char *wxkeep_runtime_test_dylib_version(void);
// R6 接线缝：最近一次 key 快照读回（返回长度，0=无；cap<=0/out==NULL=-1 拒绝——151 轮 lane3：负 cap 曾致 NUL 落点负下标越界写）。
int wxkeep_runtime_test_last_key(char *out, int cap);
// R6 接线缝：证据计数读回（clhit/clmissq/clget/clinner/clkey/直调次数）。
void wxkeep_runtime_test_clone_rd_counts(int *hits, int *misses, int *gets,
                                         int *inner, int *keys, int *lookups,
                                         int *svc2);
// R11 parse 锚定缝：clone_parse_run 直驱（注入式武装，serialized 纪律）。
int wxkeep_runtime_test_clone_parse_invoke(unsigned long long cand,
                                           unsigned long long obj,
                                           unsigned long keyctor_fn,
                                           unsigned long lookup_fn,
                                           unsigned long wrap_fn,
                                           unsigned long getter_fn,
                                           unsigned long x2single_fn,
                                           unsigned long x2ctx_fn,
                                           unsigned long base,
                                           unsigned long svc_vt_off);
// R6 接线缝：worker 直驱（fn 全部为绝对地址——测试注入 JIT 桩驱动生产
// clone_rd_run；svc 须过 [svc]==base+svc_vt_off 的 vtable 门）。返回位掩码
// 1=clhit 2=clget 4=clinner。
int wxkeep_runtime_test_clone_rd_invoke(unsigned long long svc,
                                        unsigned long long consumer,
                                        const char *key, int key_len,
                                        unsigned long lookup_fn, unsigned long wrap_fn,
                                        unsigned long getter_fn, unsigned long x2single_fn,
                                        unsigned long x2ctx_fn,
                                        unsigned long base, unsigned long svc_vt_off);
// R14 cm 直挂缝：thunk 全局读回（consumer/msg/target）。
void wxkeep_runtime_test_cm_globals(unsigned long long *consumer,
                                    unsigned long long *msg,
                                    unsigned long long *target);
// M4 接线缝（113 轮 R8）：hooks 行 ins 组字段读回（组不在场返回 -1）。
int wxkeep_runtime_test_hook_row_ins(int idx, unsigned long *ctor_off,
                                     unsigned long *amr_off, unsigned long *msg_vt,
                                     unsigned long *pub_vt, unsigned long *ctor_fs,
                                     unsigned long *amr_fs, int *pub_gated);
// M4 接线缝：clpub/clins 证据计数 + 插入护栏读回。
void wxkeep_runtime_test_clone_ins_counts(int *probes, int *matches,
                                          int *calls, int *inserts, int *cnt_caps);
// 三武装 thunk 执行级覆盖缝（129 轮遗留①）：which 0=cm 1=lu 2=clone。
// setup 装 far 端 capture stub（测试独占，用例间重装）；invoke 经 driver 装
// x0..x8/x19/q0/q1 后 bl 目标 thunk（clone 的 body 走 g_clone_message 关的
// 纯透传——合成指针零解引用）；capture 读回寄存器透传与到达 marker；
// state 读回快照（cm: consumer/msg；lu: svc/keyptr/seq；clone:
// caller_x19/caller_sp）。x64 仅 clone 平 C 直驱。
void wxkeep_runtime_test_arm_thunk_setup(int which);
void wxkeep_runtime_test_arm_thunk_invoke(int which, const unsigned long long *x,
                                          const unsigned long long *q);
int wxkeep_runtime_test_arm_thunk_capture(unsigned long long *out_x, unsigned long long *out_q);
int wxkeep_runtime_test_arm_thunk_state(int which, unsigned long long *out, int max);
// M4 接线缝：探针直驱（生产 clone_ins_probe 同一条代码；base 非 0 时按
// 认证门形态走，pub_vt_off=认证 vtable 切片偏移，0=门关闭）。
void wxkeep_runtime_test_clone_ins_probe(unsigned long long svc,
                                         unsigned long long msg_obj,
                                         unsigned long base,
                                         unsigned long pub_vt_off);
// M4 接线缝：插入 ABI 直驱（ctor/amr 为绝对地址 JIT 桩）。返回位掩码
// 1=ctor sret 双读门过 2=AMR 已调。
int wxkeep_runtime_test_clone_ins_invoke(unsigned long long publisher,
                                         unsigned long long container,
                                         unsigned long long source,
                                         unsigned long long pair_obj,
                                         unsigned long ctor_fn, unsigned long amr_fn,
                                         unsigned long base, unsigned long msg_vt_off);

#endif  /* WXKEEP_RUNTIME_H */