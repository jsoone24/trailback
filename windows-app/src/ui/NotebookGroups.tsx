import { useEffect, useState } from "react";
import type { Core, NotebookGroup } from "../core/api";

/** 여행기에 저장한 묶음 (journal.groups): the groups of the notebook that hold the chosen photo, one line each. */
export function useNotebookGroups(core: Core, tripID: string, photoID: string | null, revision: number) {
  const [groups, setGroups] = useState<NotebookGroup[]>([]);
  useEffect(() => {
    if (!photoID || !core.supports("journal.groups")) { setGroups([]); return; }
    let live = true;
    core.journalGroups(tripID, { photoIDs: [photoID] }).then((r) => { if (live) setGroups(r.groups); }).catch(() => { if (live) setGroups([]); });
    return () => { live = false; };
  }, [core, tripID, photoID, revision]);
  return groups;
}

export function NotebookGroupChips({ groups, onOpen }: { groups: NotebookGroup[]; onOpen(g: NotebookGroup): void }) {
  if (groups.length === 0) return null;
  return (
    <div className="notebook-chips caption">
      {groups.map((g) => (
        <button key={g.cellID} type="button" className="link" title="여행기에 저장한 묶음 전체 보기" onClick={() => onOpen(g)}>
          📖 {[g.chapter, g.title].filter(Boolean).join(" › ")} · 사진 {g.photos.length}장
        </button>
      ))}
    </div>
  );
}

