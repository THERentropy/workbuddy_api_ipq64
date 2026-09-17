#!/bin/sh
# ============================================================================
# workbuddy_schedule.sh —— 成长任务自动排程（cron）
#
#   workbuddy_schedule.sh sync            按 dbus 配置重装 cron 条目（启动 / 保存设置时调用）
#   workbuddy_schedule.sh run [--conc=N]  到点被 cron 拉起：按规则起队列，结果写服务日志
#   workbuddy_schedule.sh now             手工立即跑一次（排障用，忽略开关与判重）
#   workbuddy_schedule.sh show            打印当前 cron 条目（排障用）
#
# 上游（workbuddy2api-panel）没有成长任务的调度器 —— 它的 schedule 只有
# 签到 / 猫猫旅行 / 活跃上报 / 保活 / 夜猫子 / 余额刷新 / 开学季。成长任务
# 在上游侧只有「面板手动一键完成」，所以这里用插件层 cron 补上，调用同一个
# /panel/api/tasks/run_queue。
#
# 三个真机结论决定了本文件的写法：
#   1. crond 的 spool 在 /var → /tmp/var（tmpfs），重启即清空；
#      所以 cron 条目不能只装一次，必须在每次 start 时重建（见 workbuddy_config.sh）。
#   2. 配置存 dbus（落盘在 /jffs/ksdb/log，重启保留），与插件其余配置一致。
#   3. 判重靠「每个自然日只跑一次」的哨兵文件：小时列表较密时（如 8,9,21），
#      第一次触发成功后其余时点直接退出，不会重复消耗积分。
# ============================================================================

source /koolshare/scripts/base.sh
source /koolshare/scripts/workbuddy_env.sh

CRON_ID="workbuddy_growth"
SENTINEL="/tmp/workbuddy_growth.last"

# 把 "8,9,21" 解析成 cron 的 hour 字段；非法项一律丢弃，全非法则输出空
cron_hours() {
	out=""
	IFS=','
	for p in $1; do
		p=$(echo "${p}" | tr -d ' ')
		case "${p}" in
			'' | *[!0-9]*) continue ;;
		esac
		if [ "${p}" -gt 23 ]; then continue; fi
		if [ -z "${out}" ]; then
			out="${p}"
		else
			out="${out},${p}"
		fi
	done
	unset IFS
	echo "${out}"
}

# 并发收敛到 1-3：账号内串行、账号间并发，再高容易撞上游风控
clamp_conc() {
	c="$1"
	case "${c}" in '' | *[!0-9]*) c=2 ;; esac
	if [ "${c}" -lt 1 ]; then c=1; fi
	if [ "${c}" -gt 3 ]; then c=3; fi
	echo "${c}"
}

cron_install() {
	hours=$(cron_hours "$(dbus_default workbuddy_growth_hours 7)")
	conc=$(clamp_conc "$(dbus_default workbuddy_growth_conc 2)")
	cru d "${CRON_ID}" >/dev/null 2>&1
	if [ "$(dbus_default workbuddy_growth_enabled 0)" != "1" ] || [ -z "${hours}" ]; then
		return 0
	fi
	# 分钟固定 5 分：避开整点尖峰（签到/旅行也在整点），也少和上游抢连接
	cru a "${CRON_ID}" "5 ${hours} * * * /koolshare/scripts/workbuddy_schedule.sh run --conc=${conc}" >/dev/null 2>&1
}

run_once() {
	conc=$(clamp_conc "$1")
	today=$(date '+%Y-%m-%d')
	if [ "${FORCE}" != "1" ]; then
		if [ "$(dbus_default workbuddy_growth_enabled 0)" != "1" ]; then
			return 0
		fi
		if [ -f "${SENTINEL}" ] && [ "$(cat "${SENTINEL}" 2>/dev/null)" = "${today}" ]; then
			return 0
		fi
	fi
	# 开学季（school）默认交给上游的签到排程，避免这里重复触发；
	# 需要插件一并跑就 dbus set workbuddy_growth_school=1。
	school=false
	if [ "$(dbus_default workbuddy_growth_school 0)" = "1" ]; then school=true; fi
	# 先落哨兵再执行：万一队列中途失败，也不会同一天被反复重试刷爆上游
	echo "${today}" > "${SENTINEL}" 2>/dev/null
	wb_log "成长任务自动排程触发（并发 ${conc}，开学季 ${school}）"
	resp=$("${WB_CTL}" panel /panel/api/tasks/run_queue \
		--post="{\"concurrency\":${conc},\"growth\":true,\"school\":${school}}" \
		--timeout=120 2>&1)
	case "${resp}" in
		*'"started":true'*)
			total=$(echo "${resp}" | sed -n 's/.*"total": *\([0-9]*\).*/\1/p')
			wb_log "成长任务队列已启动：${total:-?} 项"
			;;
		*)
			wb_log "成长任务队列未启动：${resp}"
			;;
	esac
}

case "$1" in
	sync)
		cron_install
		;;
	show)
		cru l 2>/dev/null | grep -F "${CRON_ID}"
		;;
	run)
		shift
		conc=2
		for a in "$@"; do
			case "${a}" in
				--conc=*) conc="${a#--conc=}" ;;
			esac
		done
		FORCE=0
		run_once "${conc}"
		;;
	now)
		FORCE=1
		run_once 2
		;;
	*)
		echo "用法: workbuddy_schedule.sh <sync|show|run [--conc=N]|now>" >&2
		exit 1
		;;
esac

wb_respond