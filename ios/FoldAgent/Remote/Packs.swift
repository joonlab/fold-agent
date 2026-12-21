import Foundation

// Remote 갈래 묶음 목록 — 실제 구현은 같은 폴더의 AssistantPack.swift · OaiPack.swift · CapPack.swift · JobWatcher.swift 에 있다.
// (자리 표시였던 이 파일은 비워 둔다. 다른 갈래가 부를 공개 창구:)
//   RemoteTools.summarize(name, args, outcome:) · RemoteTools.status(name) · RemoteTools.allNames
//   Uploads.uploadAll(files) · Uploads.block(userFiles) · Uploads.turnRecord(userFiles) · Uploads.localImage(fileId)
//   DownloadSaver.save(known, file:, name:) · DownloadSaver.save(attachment, name:)
//   AttachmentRules.fileURL(attachment) · AttachmentRules.summary(list) · RoomChoice.build(store)
//   JobStore.shared.pending · JobStore.changed(알림 이름) · OaiPack.screenJPEG(화면 사진 공급)
//   FileRecordStore.blockReason(id, what) · (Records.store as? FileRecordStore)?.raw(id)
