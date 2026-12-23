module Sessions
  class SurveyAttachmentUploader < CarrierWave::Uploader::Base
    include CarrierWave::Compatibility::Paperclip
    prepend FileTranslit
    storage :file

    def extension_allowlist
      if model.respond_to?(:allowed_extensions)
        model.allowed_extensions
      else
        %w[pdf doc docx odt rtf txt]
      end
    end

    def store_dir
      "uploads/#{model.class.to_s.underscore}/#{mounted_as}/#{model.id}"
    end
  end
end
