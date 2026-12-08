#!/bin/sh

# === Get current default sink ===
default_sink_json=$(pw-metadata 0 'default.audio.sink' | sed -n "s/.* value:'\(.*\)' type.*/\1/p")
default_sink_name=$(echo "$default_sink_json" | jq -r '.name')

echo "Currently selected: \"$default_sink_name\""

# === Cache pw-dump once ===
dump=$(pw-dump)

# === Find current sink ID ===
default_sink_id=$(echo "$dump" | jq -r --arg name "$default_sink_name" '
  .[] | select(.type == "PipeWire:Interface:Node") |
  .info.props | select(."node.name" == $name) |
  ."object.id"
')

# === Collect all AVAILABLE playback sinks ===
sinks=$(echo "$dump" | jq -r --argjson cur "${default_sink_id:-null}" '
  (
    [ .[]
      | select(.type == "PipeWire:Interface:Device")
      | .id as $dev_id
      | (.info.params.EnumRoute // [])[]
      | select(.direction == "Output")
      | .available as $avail
      | (.devices // [])[]
      | { key: "\($dev_id):\(.)", value: $avail }
    ]
    | group_by(.key)
    | map({ (.[0].key): map(.value) })
    | add // {}
  ) as $route_avail |

  .[]
  | select(.type == "PipeWire:Interface:Node")
  | .info.props
  | select(."media.class" == "Audio/Sink")
  | (if ."device.id" != null and ."card.profile.device" != null then
       $route_avail["\(."device.id"):\(."card.profile.device")"]
     else
       null
     end) as $avail_list
  | select($avail_list == null or ($avail_list | any(. != "no")))
  | (."node.nick" // ."media.name" // ."node.description" // ."device.description" // ."node.name") as $label
  | if ."object.id" == $cur then
      "\(."object.id")  ▶ \($label)  [CURRENT]"
    else
      "\(."object.id")    \($label)"
    end
')

if [ -z "$sinks" ]; then
    notify-send "No available audio sinks found" -t 2000
    exit 0
fi

# === Find 0-based row index of active sink for rofi -a highlighting ===
active_index=$(printf '%s\n' "$sinks" | awk -v id="$default_sink_id" '$1 == id { print NR - 1; exit }')

# === Present choices via rofi ===
if [ -n "$active_index" ]; then
    selection=$(printf '%s\n' "$sinks" | rofi -dmenu -p "Select Audio Output" -a "$active_index")
else
    selection=$(printf '%s\n' "$sinks" | rofi -dmenu -p "Select Audio Output")
fi

# === Handle cancel ===
if [ -z "$selection" ]; then
    exit 1
fi

# === Extract selected ID ===
selection_id=$(echo "$selection" | awk '{print $1}')

# === Do nothing if already selected ===
if [ "$selection_id" = "$default_sink_id" ]; then
    exit 0
fi

# === Look up target node name and friendly label from cached dump ===
target_sink_name=$(echo "$dump" | jq -r --argjson id "$selection_id" '
  .[] | select(.type == "PipeWire:Interface:Node") |
  .info.props | select(."object.id" == $id) |
  ."node.name"
')

target_sink_nick=$(echo "$dump" | jq -r --argjson id "$selection_id" '
  .[] | select(.type == "PipeWire:Interface:Node") |
  .info.props | select(."object.id" == $id) |
  (."node.nick" // ."media.name" // ."node.description" // ."device.description" // ."node.name")
')

# === Change default sink ===
wpctl set-default "$selection_id"

# === Poll pw-metadata until the change settles (up to 1s) ===
switched=0
i=0
while [ "$i" -lt 10 ]; do
    new_sink_name=$(pw-metadata 0 'default.audio.sink' | sed -n "s/.* value:'\(.*\)' type.*/\1/p" | jq -r '.name')
    if [ "$new_sink_name" = "$target_sink_name" ]; then
        switched=1
        break
    fi
    sleep 0.1
    i=$((i + 1))
done

if [ "$switched" -ne 1 ]; then
    notify-send "Failed to change audio sink" -u critical -t 2000
    exit 1
fi

notify-send "Changed default audio sink to $target_sink_nick" -t 2000
