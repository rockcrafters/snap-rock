# merges chisel manifests: jq -rs -f merge-manifests.jq <manifests as json lines>
# a path in more than one of them gets the slices of all. anything else that
# differs is an error, since the parts were then cut from different archives
def same($what): if (unique | length) == 1 then .[0] else error("manifests differ on \($what)") end;

map(select(.kind))
# chisel numbers them from 1 in each manifest
| if any(.inode) then error("hard links need new inode numbers") else . end
| (map(select(.kind == "path")) | group_by(.path)
   | map((map(.slices) | add | unique) as $slices
         | (map(del(.slices)) | same(.[0].path)) as $_ | .[0] | .slices = $slices)) as $paths
| (map(select(.kind == "package")) | group_by(.name) | map(same(.[0].name))) as $packages
| (map(select(.kind != "path" and .kind != "package")) | unique) as $rest
| $paths + $packages + $rest | map(tojson) | sort
| "{\"jsonwall\":\"1.0\",\"schema\":\"1.0\",\"count\":\(length + 1)}", .[]
