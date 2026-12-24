# frozen_string_literal: true

# キューの表に入れる引数を暗号化する（JobQueue::EncryptedArguments。DS-01 10.6）
Rails.application.config.to_prepare do
  SolidQueue::Job.serialize :arguments, coder: JobQueue::EncryptedArguments
end
