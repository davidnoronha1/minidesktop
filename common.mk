ifndef _MD_COMMON_MK
_MD_COMMON_MK := 1

# Quiet command echoing by default; run with V=1 to show raw commands.
V ?= 0
Q := $(if $(filter 1,$(V)),,@)
MAKEFLAGS += --no-print-directory

MD_NAME ?= $(if $(NAME),$(NAME),md-$(notdir $(CURDIR)))
MD_HAS_MODE ?= 1
MD_GOALS := $(or $(MAKECMDGOALS),all)
_MD_START := $(shell date +%s)

md_tilde = $(if $(HOME),$(patsubst $(HOME)%,~%,$(1)),$(1))

# Mode metadata evaluated lazily so tool Makefiles can define OPTIMIZE/AEROGEL_OPTIMIZE after include.
_MD_OPT = $(or $(OPTIMIZE),$(AEROGEL_OPTIMIZE))
_MD_IS_PROD = $(filter 1,$(PRODUCTION))
_MD_PREFIX_HINT = $(if $(filter install reload uninstall,$(MD_GOALS)),$(call md_tilde,$(or $(BINDIR),$(PREFIX))))

# Color detection runs inside the recipe shell so [ -t 1 ] sees the real stdout.
# Honors FORCE_COLOR=1, NO_COLOR, TERM=dumb, and non-TTY pipes (e.g. install.sh).
define _MD_COLOR_SH
if [ -n "$${FORCE_COLOR:-}" ] && [ "$${FORCE_COLOR}" != "0" ]; then _md_c=1; \
elif [ "$${FORCE_COLOR:-}" = "0" ] || [ -n "$${NO_COLOR:-}" ] || [ "$${TERM:-}" = "dumb" ] || [ ! -t 1 ]; then _md_c=0; \
else _md_c=1; fi; \
if [ "$$_md_c" = "1" ]; then \
	_B=$$(printf '\033[1m'); _D=$$(printf '\033[2m'); _R=$$(printf '\033[0m'); \
	_C=$$(printf '\033[36m'); _G=$$(printf '\033[32m'); _Y=$$(printf '\033[33m'); \
else \
	_B=''; _D=''; _R=''; _C=''; _G=''; _Y=''; \
fi
endef

.PHONY: _md-banner
_md-banner:
	@$(_MD_COLOR_SH); \
	if [ "$(MAKELEVEL)" = "0" ]; then _edge="╭─"; else _edge="──"; fi; \
	_mode=""; \
	if [ "$(MD_HAS_MODE)" = "1" ]; then \
		_opt="$(_MD_OPT)"; \
		if [ -n "$(_MD_IS_PROD)" ]; then \
			_mode=" $${_D}·$${_R} $${_B}$${_G}prod$${_R}"; \
		else \
			_mode=" $${_D}·$${_R} $${_Y}dev$${_R}"; \
		fi; \
		if [ -n "$$_opt" ]; then _mode="$${_mode} $${_D}($$_opt)$${_R}"; fi; \
	fi; \
	_dest=""; \
	if [ -n "$(_MD_PREFIX_HINT)" ]; then \
		_dest=" $${_D}· → $(_MD_PREFIX_HINT)$${_R}"; \
	fi; \
	printf '%s%s%s %s%s%s%s %s·%s %s%s%s%s%s\n' \
		"$$_C" "$$_edge" "$$_R" \
		"$$_B" "$$_C" "$(MD_NAME)" "$$_R" \
		"$$_D" "$$_R" \
		"$$_B" "$(MD_GOALS)" "$$_R" \
		"$$_mode" "$$_dest"

# Usage: $(call md_step,Label,details)
define md_step
	@$(_MD_COLOR_SH); \
	printf '%s├─%s %s%-10s%s %s%s%s\n' "$$_C" "$$_R" "$$_B" "$(1)" "$$_R" "$$_D" "$(2)" "$$_R"
endef

# Usage: $(call md_done,message) — prints only for the top-level target requested.
define md_done
	$(if $(filter $@,$(MD_GOALS)),@$(_MD_COLOR_SH); \
	_elapsed=$$(( $$(date +%s) - $(_MD_START) )); \
	if [ "$$_elapsed" -ge 1 ]; then _dur=" ($${_elapsed}s)"; else _dur=" (<1s)"; fi; \
	printf '%s╰─%s %s%s%-10s%s %s%s%s%s\n' "$$_C" "$$_R" "$$_B" "$$_G" "Done" "$$_R" "$(1)" "$$_D" "$$_dur" "$$_R")
endef

endif
