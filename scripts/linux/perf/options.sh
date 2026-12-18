# Shared remote/native benchmark options. The CLI forwards only validated values.
perf_options() {
  sizes=small,large runs=5 soak=10 idle=30 only=
  while (( $# )); do
    if (( $# < 2 )); then echo "Missing value for $1" >&2; return 2; fi
    case "$1" in
      --sizes) sizes="$2" ;;
      --runs) runs="$2" ;;
      --soak-minutes) soak="$2" ;;
      --idle-seconds) idle="$2" ;;
      --only) only="$2" ;;
      *) echo "Unknown benchmark option: $1" >&2; return 2 ;;
    esac
    shift 2
  done
  if [[ ! "$sizes" =~ ^(small|large|small,large|large,small)$ ||
        ! "$runs" =~ ^[1-9][0-9]*$ || ! "$soak" =~ ^[0-9]+$ ||
        ! "$idle" =~ ^[1-9][0-9]*$ ||
        ( -n "$only" && ! "$only" =~ ^[a-z_]+(,[a-z_]+)*$ ) ]]; then
    echo 'Invalid benchmark options.' >&2
    return 2
  fi
  local scenario allowed=",cold_start,open_conversation,back_to_board,chat,settings,new_task,done_archive,card_menu,plugins_menu,scheduled_popover,scroll_board,keystroke,model_picker,scroll_transcript,idle,soak,"
  for scenario in ${only//,/ }; do
    if [[ "$allowed" != *",$scenario,"* ]]; then
      echo "Unknown benchmark scenario: $scenario" >&2
      return 2
    fi
  done
}
