# frozen_string_literal: true

# One import supplies every source-backed example in this process. The
# inventory is usable only after both import and class loading succeed.
module SharedRuntimeImport
  def prepared?
    @prepared == true
  end

  def prepare!
    return self if prepared?
    raise @preparation_error if @preparation_error

    prepare_inventory!
    @prepared = true
    self
  rescue StandardError => e
    # Do not retry a broken multi-minute import for every module or obscure
    # the original diagnostic with lookups in a partial inventory.
    @preparation_error = e
    raise
  end
end
