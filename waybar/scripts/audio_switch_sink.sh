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

# === Collect all other AVAILABLE playback sinks (exclude current) ===
other_sinks=$(echo "$dump" | jq -r --argjson cur "$default_sink_id" '
  # Map "device_id:card_profile_device" -> list of availability states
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
  | select(."object.id" != $cur)
  | (if ."device.id" != null and ."card.profile.device" != null then
       $route_avail["\(."device.id"):\(."card.profile.device")"]
     else
       null
     end) as $avail_list
  # Keep if no route info exists (virtual sinks) or at least one route is not "no"
  | select($avail_list == null or ($avail_list | any(. != "no")))
  | "\(.["object.id"]) \(.["node.nick"] // .["media.name"] // .["node.description"] // .["device.description"] // .["node.name"])"
')

if [ -z "$other_sinks" ]; then
    notify-send "No other available audio sinks found" -t 2000
    exit 0
fi

# === Present choices via rofi ===
selection=$(printf '%s\n' "$other_sinks" | rofi -dmenu -p "Select Audio Output")

# === Handle cancel ===
if [ -z "$selection" ]; then
    exit 1
fi

# === Extract selected ID ===
selection_id=$(echo "$selection" | awk '{print $1}')

# === Change default sink ===
wpctl set-default "$selection_id"

# === Verify change ===
new_sink_json=$(pw-metadata 0 'default.audio.sink' | sed -n "s/.* value:'\(.*\)' type.*/\1/p")
new_sink_name=$(echo "$new_sink_json" | jq -r '.name')

new_dump=$(pw-dump)
new_sink_id=$(echo "$new_dump" | jq -r --arg name "$new_sink_name" '
  .[] | select(.type == "PipeWire:Interface:Node") |
  .info.props | select(."node.name" == $name) |
  ."object.id"
')

if [ "$new_sink_id" != "$selection_id" ]; then
    notify-send "Failed to change audio sink" -u critical -t 2000
    exit 1
fi

# === Get friendly name for notification ===
new_sink_nick=$(echo "$new_dump" | jq -r --arg name "$new_sink_name" '
  .[] | select(.type == "PipeWire:Interface:Node") |
  .info.props | select(."node.name" == $name) |
  (."node.nick" // ."media.name" // ."node.description" // ."device.description" // $name)
')

notify-send "Changed default audio sink to $new_sink_nick" -t 2000
